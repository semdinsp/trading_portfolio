defmodule TradingPortfolio.Sources.Fetcher do
  @moduledoc """
  Reads every source once. The only module that does I/O against other
  apps, and only through `McpClient.call/3` and `RestClient.get/3`, both
  allowlisted (`TradingPortfolio.Sources.ReadOnly`).

  `fetch_all/0` returns `%{app => {:ok, data} | {:error, reason}}`. A
  source that fails is reported, never replaced by older data.
  """

  require Logger

  alias TradingPortfolio.Sources.{McpClient, Normalize, RestClient}

  @paper_stages ~w(quarantine test_portfolio)
  @trades_page 500
  @max_trade_pages 40

  def fetch_all do
    TradingPortfolio.Sources.apps()
    |> Task.async_stream(&{&1, fetch(&1)}, timeout: :infinity, max_concurrency: 6, ordered: true)
    |> Map.new(fn {:ok, pair} -> pair end)
  end

  @doc "Fetch one source. Any error from any call fails the whole source."
  def fetch(app) do
    started = System.monotonic_time(:millisecond)

    result =
      try do
        do_fetch(app)
      rescue
        e -> {:error, Exception.message(e)}
      end

    ms = System.monotonic_time(:millisecond) - started
    Logger.info("source #{app}: #{elem(result, 0)} in #{ms}ms")
    result
  end

  # --- paper apps -----------------------------------------------------

  defp do_fetch(:trading_system) do
    with {:ok, versions} <-
           collect(@paper_stages, fn stage ->
             with {:ok, body} <-
                    RestClient.get(:trading_system, "/api/v1/versions/metrics",
                      lifecycle_stage: stage,
                      limit: 500
                    ) do
               {:ok, Normalize.versions(:trading_system, body["versions"] || [])}
             end
           end) do
      with_reports(:trading_system, List.flatten(versions))
    end
  end

  defp do_fetch(:trading_options_sim) do
    with {:ok, versions} <-
           collect(@paper_stages, fn stage ->
             with {:ok, body} <-
                    RestClient.get(:trading_options_sim, "/api/v1/versions",
                      stage: stage,
                      limit: 500
                    ) do
               {:ok, Normalize.versions(:trading_options_sim, body)}
             end
           end) do
      with_reports(:trading_options_sim, List.flatten(versions))
    end
  end

  defp do_fetch(:trading_pairs) do
    with {:ok, versions} <-
           collect(@paper_stages, fn stage ->
             with {:ok, body} <-
                    RestClient.get(:trading_pairs, "/api/v1/strategies", stage: stage) do
               {:ok, Normalize.versions(:trading_pairs, body)}
             end
           end) do
      with_reports(:trading_pairs, List.flatten(versions))
    end
  end

  # --- trading_live ---------------------------------------------------

  defp do_fetch(:trading_live) do
    with {:ok, strategies} <- McpClient.call(:trading_live, "list_strategies"),
         {:ok, regime_all} <-
           McpClient.call(:trading_live, "get_expectancy_by_regime_all", %{mode: "all"}),
         {:ok, allocation} <- McpClient.call(:trading_live, "get_allocation_state"),
         {:ok, limits} <- Normalize.allocation_limits(allocation) do
      regime_rows = (regime_all["rows"] || []) ++ (regime_all["strategies_without_rows"] || [])
      records = Normalize.live_strategies(strategies, regime_rows)

      with {:ok, closes} <- collect(records, &live_trades/1) do
        records =
          records
          |> Enum.zip(closes)
          |> Enum.map(fn {r, cs} -> Map.put(r, :closes, cs) end)

        {:ok, %{records: records, limits: limits}}
      end
    end
  end

  defp do_fetch(:trading_signal) do
    with {:ok, raw} <- McpClient.call(:trading_signal, "get_current_regime"),
         {:ok, regime} <- Normalize.current_regime(raw) do
      {:ok, regime}
    end
  end

  defp do_fetch(:trading_risk) do
    with {:ok, raw} <- McpClient.call(:trading_risk, "get_pnl_now") do
      Normalize.net_liquidation(raw)
    end
  end

  defp live_trades(record), do: live_trades(record, nil, [], 0)

  defp live_trades(record, _cursor, acc, @max_trade_pages) do
    Logger.warning("trading_live #{record.version_id}: stopped after #{@max_trade_pages} pages")
    {:ok, Normalize.live_closes(record, acc)}
  end

  defp live_trades(record, cursor, acc, page) do
    args =
      %{strategy_id: record.version_id, limit: @trades_page, live: "all"}
      |> then(&if(cursor, do: Map.put(&1, :cursor, cursor), else: &1))

    with {:ok, body} <- McpClient.call(:trading_live, "list_trades", args) do
      acc = acc ++ (body["trades"] || [])

      if body["has_more"] && body["next_cursor"],
        do: live_trades(record, body["next_cursor"], acc, page + 1),
        else: {:ok, Normalize.live_closes(record, acc)}
    end
  end

  # --- helpers --------------------------------------------------------

  defp with_reports(app, versions) do
    versions = Enum.uniq_by(versions, & &1.version_id)

    with {:ok, reports} <-
           collect(versions, fn v ->
             case RestClient.get(app, "/api/v1/versions/#{v.version_id}/regime_edge") do
               {:ok, body} -> Normalize.regime_report(app, body)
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

  # Map `fun` over `items` (4 at a time); the first error wins.
  defp collect(items, fun) do
    items
    |> Task.async_stream(fun, timeout: :infinity, max_concurrency: 4, ordered: true)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {:ok, v}}, {:ok, acc} -> {:cont, {:ok, [v | acc]}}
      {:ok, {:error, _} = err}, _ -> {:halt, err}
      {:exit, reason}, _ -> {:halt, {:error, "task exited: #{inspect(reason)}"}}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      err -> err
    end
  end
end
