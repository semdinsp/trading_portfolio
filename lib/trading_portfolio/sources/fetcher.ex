defmodule TradingPortfolio.Sources.Fetcher do
  @moduledoc """
  Reads every source once. The only module that does I/O against other
  apps, and only through `McpClient.call/3` and `RestClient.get/3`, both
  allowlisted (`TradingPortfolio.Sources.ReadOnly`).

  `fetch_all/0` returns `%{app => {:ok, data} | {:error, reason}}`. A
  source that fails, returns an unexpected shape, or would only be partly
  read (a page cap hit) is reported as an error, never as empty or
  truncated data, and never replaced by older data.

  Each source has an overall deadline (`:source_deadline_ms`, default
  60 s): Req's per-request timeout alone would let a source with many
  pages hold up the morning snapshot for minutes. A source past its
  deadline is stopped and reported down.
  """

  require Logger

  alias TradingPortfolio.Sources.{McpClient, Normalize, RestClient}

  @paper_stages ~w(quarantine test_portfolio)
  # trading_options_sim clamps `limit` to 100 and trading_system pages
  # too: page by `offset` until `total_count`.
  @page_size 100
  @max_version_pages 50
  @trades_page 500
  @max_trade_pages 40

  def fetch_all do
    # Each fetch enforces its own deadline, so this stream needs none.
    TradingPortfolio.Sources.apps()
    |> Task.async_stream(&{&1, fetch(&1)}, timeout: :infinity, max_concurrency: 6, ordered: true)
    |> Map.new(fn {:ok, pair} -> pair end)
  end

  def deadline_ms, do: Application.get_env(:trading_portfolio, :source_deadline_ms, 60_000)

  @doc """
  trading_signal's live label only, without the last-session fallback:
  the after-the-open check must not confirm from yesterday's label.
  """
  def current_regime do
    guarded(fn ->
      with {:ok, raw} <- McpClient.call(:trading_signal, "get_current_regime") do
        Normalize.current_regime(raw)
      end
    end)
  end

  @doc """
  Fetch one source. Any error from any call fails the whole source, and
  so does running past `deadline_ms` (option, default `deadline_ms/0`).
  """
  def fetch(app, opts \\ []) do
    started = System.monotonic_time(:millisecond)
    deadline = Keyword.get(opts, :deadline_ms, deadline_ms())

    task = Task.async(fn -> guarded(fn -> do_fetch(app) end) end)

    # Killing the task also kills the page and trade tasks linked to it.
    result =
      case Task.yield(task, deadline) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        {:exit, reason} -> {:error, "fetch exited: #{inspect(reason, limit: 5)}"}
        nil -> {:error, "timed out after #{deadline} ms; source marked down"}
      end

    ms = System.monotonic_time(:millisecond) - started
    Logger.info("source #{app}: #{elem(result, 0)} in #{ms}ms")
    result
  end

  # --- paper apps -----------------------------------------------------

  defp do_fetch(:trading_system) do
    with {:ok, versions} <-
           collect(@paper_stages, fn stage ->
             with {:ok, rows} <-
                    paged(
                      :trading_system,
                      "/api/v1/versions/metrics",
                      [lifecycle_stage: stage],
                      "versions"
                    ) do
               {:ok, Normalize.versions(:trading_system, rows)}
             end
           end) do
      with_reports(:trading_system, List.flatten(versions))
    end
  end

  defp do_fetch(:trading_options_sim) do
    with {:ok, versions} <-
           collect(@paper_stages, fn stage ->
             with {:ok, rows} <-
                    paged(
                      :trading_options_sim,
                      "/api/v1/versions",
                      [stage: stage],
                      "strategy_versions"
                    ) do
               {:ok, Normalize.versions(:trading_options_sim, %{"strategy_versions" => rows})}
             end
           end) do
      with_reports(:trading_options_sim, List.flatten(versions))
    end
  end

  defp do_fetch(:trading_pairs) do
    with {:ok, versions} <-
           collect(@paper_stages, fn stage ->
             with {:ok, body} <-
                    RestClient.get(:trading_pairs, "/api/v1/strategies", stage: stage),
                  {:ok, rows} <- require_list(body, "strategies") do
               {:ok, Normalize.versions(:trading_pairs, rows)}
             end
           end) do
      with_reports(:trading_pairs, List.flatten(versions))
    end
  end

  # --- trading_live ---------------------------------------------------

  defp do_fetch(:trading_live) do
    with {:ok, strategies} <- McpClient.call(:trading_live, "list_strategies"),
         {:ok, strategy_rows} <- require_list(strategies, "strategies"),
         {:ok, regime_all} <-
           McpClient.call(:trading_live, "get_expectancy_by_regime_all", %{mode: "all"}),
         {:ok, allocation} <- McpClient.call(:trading_live, "get_allocation_state"),
         {:ok, limits} <- Normalize.allocation_limits(allocation),
         {:ok, rows} <- require_list(regime_all, "rows") do
      regime_rows = rows ++ (regime_all["strategies_without_rows"] || [])
      records = Normalize.live_strategies(strategy_rows, regime_rows)

      with {:ok, closes} <- collect(records, &live_trades/1) do
        records =
          records
          |> Enum.zip(closes)
          |> Enum.map(fn {r, cs} -> Map.put(r, :closes, cs) end)

        {:ok, %{records: records, limits: limits}}
      end
    end
  end

  # The live label is nil until trading_signal has evaluated one (after
  # hours, after a restart). Fall back to the label of its last label
  # change, which follows the same buffered rule as the live label; only
  # if that is missing, to the last session's closing label, which does not.
  defp do_fetch(:trading_signal) do
    with {:ok, raw} <- McpClient.call(:trading_signal, "get_current_regime") do
      case Normalize.current_regime(raw) do
        {:ok, regime} -> {:ok, regime}
        {:error, _} -> last_known_regime()
      end
    end
  end

  # get_pnl_now names the account; get_account_equity adds when the figure
  # was observed and the base currency's USD rate. If that second call
  # fails, the get_pnl_now figure stands on its own (no rate).
  defp do_fetch(:trading_risk) do
    with {:ok, raw} <- McpClient.call(:trading_risk, "get_pnl_now"),
         {:ok, nl} <- Normalize.net_liquidation(raw) do
      {:ok, with_equity(nl)}
    end
  end

  defp with_equity(%{account_id: id} = nl) when is_binary(id) do
    with {:ok, body} <- McpClient.call(:trading_risk, "get_account_equity", %{account_id: id}),
         {:ok, eq} <- Normalize.account_equity(body) do
      eq
    else
      _ -> nl
    end
  end

  defp with_equity(nl), do: nl

  defp last_known_regime do
    case last_change_regime() do
      {:ok, regime} -> {:ok, regime}
      _ -> last_session_regime()
    end
  end

  defp last_change_regime do
    today = Date.utc_today()
    args = %{from: Date.to_iso8601(Date.add(today, -30)), to: Date.to_iso8601(today)}

    with {:ok, body} <- McpClient.call(:trading_signal, "list_regime_transitions", args) do
      Normalize.last_change_regime(body)
    end
  end

  defp last_session_regime do
    today = Date.utc_today()
    args = %{from: Date.to_iso8601(Date.add(today, -14)), to: Date.to_iso8601(today)}

    with {:ok, body} <- McpClient.call(:trading_signal, "list_regime_sessions", args) do
      Normalize.last_session_regime(body)
    end
  end

  # One MCP session per strategy, reused across its pages.
  defp live_trades(record) do
    McpClient.with_session(:trading_live, fn call ->
      page_trades(call, record, nil, [], 0)
    end)
  end

  defp page_trades(_call, record, _cursor, _acc, @max_trade_pages) do
    {:error,
     "trading_live #{record.version_id}: history longer than #{@max_trade_pages} pages; " <>
       "refusing to judge on a truncated record"}
  end

  defp page_trades(call, record, cursor, acc, page) do
    args =
      %{strategy_id: record.version_id, limit: @trades_page, live: "all"}
      |> then(&if(cursor, do: Map.put(&1, :cursor, cursor), else: &1))

    with {:ok, body} <- call.("list_trades", args),
         {:ok, rows} <- require_list(body, "trades") do
      acc = [rows | acc]

      if body["has_more"] && body["next_cursor"],
        do: page_trades(call, record, body["next_cursor"], acc, page + 1),
        else: {:ok, Normalize.live_closes(record, acc |> Enum.reverse() |> Enum.concat())}
    end
  end

  # --- helpers --------------------------------------------------------

  # Every page of a `{key => [...], "total_count" => n}` endpoint.
  defp paged(app, path, params, key), do: paged(app, path, params, key, 0, [], 0)

  defp paged(app, path, _params, _key, _offset, _acc, @max_version_pages),
    do: {:error, "#{app} #{path}: more than #{@max_version_pages} pages"}

  defp paged(app, path, params, key, offset, acc, page) do
    with {:ok, body} <- RestClient.get(app, path, params ++ [limit: @page_size, offset: offset]),
         {:ok, rows} <- require_list(body, key) do
      acc = [rows | acc]
      seen = offset + length(rows)

      case body["total_count"] do
        total when not is_integer(total) ->
          {:error, "#{app} #{path}: no total_count in response"}

        total when seen >= total or rows == [] ->
          all = acc |> Enum.reverse() |> Enum.concat()
          unique = all |> Enum.uniq_by(&(&1["strategy_version_id"] || &1["id"])) |> length()

          # Offset paging is not stable upstream (rows can shift between
          # pages): a short count means something was skipped.
          if unique < total,
            do: {:error, "#{app} #{path}: read #{unique} of #{total} (rows moved while paging)"},
            else: {:ok, all}

        _ ->
          paged(app, path, params, key, seen, acc, page + 1)
      end
    end
  end

  defp require_list(%{} = body, key) do
    case body[key] do
      rows when is_list(rows) -> {:ok, rows}
      _ -> {:error, "unexpected response: no #{inspect(key)} list"}
    end
  end

  defp require_list(_body, key), do: {:error, "unexpected response: no #{inspect(key)} list"}

  defp with_reports(app, versions) do
    versions = Enum.uniq_by(versions, & &1.version_id)

    with {:ok, reports} <-
           collect(versions, fn v ->
             case RestClient.get(app, "/api/v1/versions/#{v.version_id}/regime_edge") do
               {:ok, %{} = body} -> Normalize.regime_report(app, body)
               {:ok, _} -> {:error, "regime report is not a JSON object"}
               {:error, :not_found} -> {:ok, nil}
               error -> error
             end
           end) do
      records =
        versions
        |> Enum.zip(reports)
        |> Enum.map(fn {v, report} ->
          Map.merge(v, %{report: report, r_unit: Normalize.r_unit(app)})
        end)

      {:ok, %{records: records}}
    end
  end

  # Map `fun` over `items` (4 at a time); the first error wins. Each task
  # rescues its own exceptions: a raise inside a linked task would
  # otherwise take down the caller instead of failing this one source.
  defp collect(items, fun) do
    items
    |> Task.async_stream(fn item -> guarded(fn -> fun.(item) end) end,
      timeout: :infinity,
      max_concurrency: 4,
      ordered: true
    )
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {:ok, v}}, {:ok, acc} -> {:cont, {:ok, [v | acc]}}
      {:ok, {:error, _} = err}, _ -> {:halt, err}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      err -> err
    end
  end

  defp guarded(fun) do
    case fun.() do
      {:ok, _} = ok -> ok
      {:error, _} = err -> err
      other -> {:error, "unexpected result: #{inspect(other, limit: 5)}"}
    end
  rescue
    e -> {:error, "#{inspect(e.__struct__)}: #{Exception.message(e)}"}
  end
end
