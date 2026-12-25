defmodule TradingPortfolio.Sources.Normalize do
  @moduledoc """
  Raw source JSON → this app's shapes. Pure; every function here is
  tested against fixtures copied from the source apps' serializers.

  Contracts were verified against the sibling code on 2026-12-21; see
  `docs/SOURCE_CONTRACTS.md` for the field-by-field map and the gaps.
  """

  alias TradingPortfolio.Evidence.Close

  @r_units %{
    trading_system: :stop_distance,
    trading_options_sim: :premium_at_risk,
    trading_pairs: :stop_pct_of_gross,
    trading_live: :stop_distance
  }

  @doc "Each app's R denominator. R is never compared or averaged across apps."
  def r_unit(app), do: Map.fetch!(@r_units, app)

  @doc """
  Lifecycle stage → `:discovery | :quarantine | :promoted | :retired`.
  All three paper apps call promotion `test_portfolio`.
  """
  def stage("quarantine"), do: :quarantine
  def stage("test_portfolio"), do: :promoted
  def stage("discovery"), do: :discovery
  def stage("retired"), do: :retired
  def stage(_), do: :unknown

  # --- paper versions -------------------------------------------------

  @doc """
  Version rows from one paper app's list endpoint, as
  `%{app, version_id, name, stage}`.
  """
  def versions(:trading_system, %{"strategy_versions" => rows}), do: system_versions(rows)
  def versions(:trading_system, rows) when is_list(rows), do: system_versions(rows)

  def versions(:trading_options_sim, %{"strategy_versions" => rows}) do
    Enum.map(rows, fn r ->
      %{
        app: :trading_options_sim,
        version_id: r["id"],
        name: "strategy #{short(r["strategy_id"])} v#{r["version"]}",
        stage: stage(r["lifecycle_stage"])
      }
    end)
  end

  def versions(:trading_pairs, rows) when is_list(rows) do
    Enum.map(rows, fn r ->
      %{
        app: :trading_pairs,
        version_id: r["id"],
        name: r["name"],
        stage: stage(r["lifecycle_stage"])
      }
    end)
  end

  def versions(:trading_pairs, %{"strategies" => rows}), do: versions(:trading_pairs, rows)

  # trading_system: /versions/metrics?lifecycle_stage= rows carry the name;
  # /versions rows don't.
  defp system_versions(rows) do
    Enum.map(rows, fn r ->
      %{
        app: :trading_system,
        version_id: r["strategy_version_id"] || r["id"],
        name:
          if(r["strategy_name"],
            do: "#{r["strategy_name"]} v#{r["version"]}",
            else: "version #{short(r["id"])}"
          ),
        stage: stage(r["lifecycle_stage"])
      }
    end)
  end

  # --- regime reports -------------------------------------------------

  @doc """
  A paper app's `/versions/:id/regime_edge` → a report for
  `Eligibility.from_report/1`, or `{:error, reason}` if it is not
  entry-labelled (a closing-label report never reaches evidence).

  The three apps differ: trading_system returns `lcb95` *and*
  `lcb95_adjusted` and every bucket; trading_options_sim and trading_pairs
  return only `lcb95`, already Bonferroni-adjusted, no `sd`, and only
  buckets meeting their floor. The adjusted bound is taken as reported;
  `sd` is backed out from it where absent.
  """
  @spec regime_report(atom(), map()) :: {:ok, map()} | {:error, String.t()}
  def regime_report(app, %{"label_basis" => "entry"} = json) do
    overall = json["overall"] || %{}
    top_z = num(json["z_adjusted"])

    buckets =
      Enum.map(json["buckets"] || [], fn b ->
        mean = num(b["mean_session_r"])
        n = b["n_sessions"]
        lcb_adj = if app == :trading_system, do: num(b["lcb95_adjusted"]), else: num(b["lcb95"])
        z = top_z || num(b["z"])

        %{
          regime: b["regime_label"],
          n_closes: b["n_closes"],
          n_sessions: n,
          mean: mean,
          sd: num(b["sd_session_r"]) || back_out_sd(mean, lcb_adj, z, n),
          z_adjusted: z,
          lcb95_adjusted: lcb_adj
        }
      end)

    {:ok,
     %{
       app: app,
       version_id: json["version_id"],
       label_basis: "entry",
       r_basis: json["r_basis"],
       r_unit: r_unit(app),
       overall: %{
         n_closes: overall["n_closes"],
         n_sessions: overall["n_sessions"],
         mean: num(overall["mean_session_r"])
       },
       buckets: buckets,
       window: json["window"] || %{"start" => json["window_start"], "end" => json["window_end"]}
     }}
  end

  def regime_report(_app, json),
    do: {:error, "regime report label_basis is #{inspect(json["label_basis"])}, not \"entry\""}

  defp back_out_sd(mean, lcb, z, n)
       when is_number(mean) and is_number(lcb) and is_number(z) and z > 0 and is_integer(n) and
              n > 0,
       do: (mean - lcb) * :math.sqrt(n) / z

  defp back_out_sd(_, _, _, _), do: nil

  # --- trading_live ---------------------------------------------------

  @doc """
  trading_live strategies (`list_strategies`), enriched with `source_app`
  from `get_expectancy_by_regime_all` rows (the only tool that carries it).
  """
  def live_strategies(%{"strategies" => rows}, regime_rows),
    do: live_strategies(rows, regime_rows)

  def live_strategies(rows, regime_rows) when is_list(rows) do
    regime_rows = List.wrap(regime_rows)
    source_app = Map.new(regime_rows, fn r -> {r["strategy_id"], r["source_app"]} end)

    # `list_strategies.live` stays true after a deactivation (drawdown kill
    # included); `active` comes only on the regime rows. A strategy with no
    # rows yet has unknown activity (nil), never assumed active.
    active =
      regime_rows
      |> Enum.filter(&is_boolean(&1["active"]))
      |> Map.new(fn r -> {r["strategy_id"], r["active"]} end)

    Enum.map(rows, fn r ->
      %{
        app: :trading_live,
        version_id: r["id"],
        name: r["title"],
        source_version_id: r["source_version_id"],
        source_app: source_app |> Map.get(r["id"]) |> app_atom(),
        active: Map.get(active, r["id"]),
        # "Running" in trading_live, real money or simulated (decision
        # 2026-12-22): only a deactivation stops it. `mode` says which.
        live?: Map.get(active, r["id"]) != false,
        mode: if(r["live"] == true, do: :live, else: :simulated),
        direction: r["direction"],
        asset_class: r["asset_class"],
        symbols: r["symbols"] || []
      }
    end)
  end

  defp app_atom("trading_system"), do: :trading_system
  defp app_atom("trading_options_sim"), do: :trading_options_sim
  defp app_atom("trading_pairs"), do: :trading_pairs
  defp app_atom(_), do: nil

  @doc """
  trading_live `list_trades` rows (fills) → `%Close{}` for one strategy.

  Each closing fill is joined to its opening fill via `entry_fill_id`:
  the entry regime, dollars at risk and entry price live on the opening
  fill only. A close whose opening fill is missing, or whose label was
  backfilled rather than observed at entry (`regime_source` other than
  `"live"`), keeps `entry_regime: nil` and counts toward the overall mean
  only. Churn is not exposed by
  `list_trades` (a known gap), so `churn?` is false here.
  """
  @spec live_closes(map(), [map()]) :: [Close.t()]
  def live_closes(strategy, fills) do
    by_id = Map.new(fills, &{&1["fill_id"], &1})

    fills
    |> Enum.filter(&(not is_nil(&1["entry_fill_id"]) and not is_nil(&1["r_multiple_net"])))
    |> Enum.map(fn exit ->
      entry = Map.get(by_id, exit["entry_fill_id"], %{})
      entered_at = datetime(exit["entered_at"]) || datetime(entry["filled_at"])

      %Close{
        app: :trading_live,
        version_id: strategy.version_id,
        source_version_id: strategy[:source_version_id],
        trade_id: exit["fill_id"],
        session_date: session_date(entered_at),
        # Only a label observed at entry counts. A "backfilled" label was
        # copied from the session's end-of-day label (mix
        # backfill_fill_regime in trading_live).
        entry_regime: if(entry["regime_source"] == "live", do: entry["regime_label"]),
        r: num(exit["r_multiple_net"]),
        r_unit: :stop_distance,
        pnl_net: num(exit["realized_pnl_net"]),
        pnl_gross: num(exit["realized_pnl_gross"]),
        entered_at: entered_at,
        exited_at: datetime(exit["filled_at"]),
        symbol: exit["underlying_symbol"] || exit["symbol"],
        side: side(strategy[:direction], exit),
        quantity: num(exit["quantity"]),
        multiplier: num(exit["multiplier"]) || 1.0,
        entry_price: num(entry["fill_price"]),
        risk_dollars: num(entry["risk_at_entry"]) || num(exit["risk_at_entry"]),
        simulated?: exit["simulated"] == true
      }
    end)
    |> Enum.reject(&(is_nil(&1.session_date) or is_nil(&1.r)))
  end

  defp side("long", _), do: :long
  defp side("short", _), do: :short
  defp side(_, %{"right" => "P"}), do: :short
  defp side(_, _), do: nil

  # --- trading_signal / trading_risk ----------------------------------

  @doc """
  `get_current_regime` → `%{label, session_date, evaluated_at}`, or
  `{:error, ...}` when the signal process isn't running.
  """
  def current_regime(%{"not_started" => true}), do: {:error, "regime signal not started"}

  def current_regime(%{"label" => label} = r) when is_binary(label) and label != "" do
    {:ok,
     %{
       label: label,
       session_date: date(r["session_date"]),
       evaluated_at: datetime(r["evaluated_at"]),
       label_since: r["label_since"],
       source: :current
     }}
  end

  def current_regime(%{"label" => _}), do: {:error, "trading_signal returned no regime label"}
  def current_regime(_), do: {:error, "unexpected get_current_regime shape"}

  @doc """
  The label in force at trading_signal's last label change, from
  `list_regime_transitions` rows (oldest first). trading_signal writes a
  row at every change and at the first label after each restart, so the
  last row's `to_label` is the live label as it last stood. Preferred over
  `last_session_regime/1`, whose closing label ignores the live label's
  buffer and can differ from it.
  """
  def last_change_regime(%{"transitions" => rows}) when is_list(rows) do
    rows
    |> Enum.filter(&(is_binary(&1["to_label"]) and &1["to_label"] != ""))
    |> List.last()
    |> case do
      nil ->
        {:error, "trading_signal recorded no label change in the last 30 days"}

      r ->
        {:ok,
         %{
           label: r["to_label"],
           session_date: date(r["session_date"]),
           evaluated_at: nil,
           label_since: r["label_since"],
           source: :last_change
         }}
    end
  end

  def last_change_regime(_), do: {:error, "unexpected list_regime_transitions shape"}

  @doc """
  The last known label from `list_regime_sessions` rows (oldest first):
  the most recent session that has a label. That is the session's closing
  label; it only chooses which plan is primary (every label gets an
  alternative), never evidence.
  """
  def last_session_regime(%{"sessions" => rows}) when is_list(rows) do
    rows
    |> Enum.filter(&(is_binary(&1["regime_label"]) and &1["regime_label"] != ""))
    |> List.last()
    |> case do
      nil ->
        {:error,
         "trading_signal has no current label and no labelled session in the last 14 days"}

      r ->
        {:ok,
         %{
           label: r["regime_label"],
           session_date: date(r["session_date"]),
           evaluated_at: nil,
           label_since: nil,
           source: :last_session
         }}
    end
  end

  def last_session_regime(_), do: {:error, "unexpected list_regime_sessions shape"}

  @doc """
  Net liquidation from trading_risk `get_pnl_now`: IBKR's base-currency
  value for the account streaming on the hub. No timestamp is supplied.
  """
  def net_liquidation(%{"active_balances" => %{"NetLiquidation" => %{"value" => v} = nl}} = r) do
    case num(v) do
      nil ->
        {:error, "NetLiquidation not numeric"}

      value ->
        {:ok, %{value: value, currency: nl["currency"], account_id: r["active_account_id"]}}
    end
  end

  def net_liquidation(_), do: {:error, "no NetLiquidation for an active account"}

  @doc """
  trading_risk `get_account_equity`: net liquidation in its base currency,
  when it was observed, and the base currency's rate to USD (nil when
  trading_risk holds none; never guessed).
  """
  def account_equity(%{"net_liquidation" => v, "base_currency" => cur} = r) when is_binary(cur) do
    case num(v) do
      nil ->
        {:error, "get_account_equity has no numeric net_liquidation"}

      value ->
        {:ok,
         %{
           value: value,
           currency: cur,
           account_id: r["account_id"],
           as_of: r["as_of"],
           usd_rate: num(get_in(r, ["fx_to_usd", cur])),
           fx_as_of: r["fx_as_of"]
         }}
    end
  end

  def account_equity(_), do: {:error, "unexpected get_account_equity shape"}

  @doc "trading_live `get_allocation_state` → limits as fractions of equity."
  def allocation_limits(%{"settings" => s} = state) do
    {:ok,
     %{
       account_equity: num(s["account_equity"]),
       risk_per_trade: pct(s["risk_per_trade_pct"]),
       max_open_risk: pct(s["max_open_risk_pct"]),
       max_gross_notional: pct(s["max_gross_notional_pct"]),
       buckets:
         Enum.map(state["buckets"] || [], fn b ->
           %{
             name: b["name"],
             max_open_risk: pct(b["max_open_risk_pct"]),
             max_gross_notional: pct(b["max_gross_notional_pct"]),
             max_positions: b["max_positions"]
           }
         end),
       exposures: state["exposures"] || [],
       # strategy_id => [%{symbol, bucket, side}] from trading_live's own
       # exposure config (direction x beta), so a long put is :short_market.
       strategy_exposures:
         Map.new(state["strategies"] || [], fn st ->
           {st["strategy_id"],
            Enum.map(st["symbols"] || [], fn x ->
              %{symbol: x["symbol"], bucket: x["bucket"], side: market_side(x["exposure"])}
            end)}
         end)
     }}
  end

  def allocation_limits(_), do: {:error, "unexpected get_allocation_state shape"}

  defp market_side("long_market"), do: :long_market
  defp market_side("short_market"), do: :short_market
  defp market_side(_), do: :unmapped

  # --- helpers --------------------------------------------------------

  defdelegate session_date(dt), to: TradingPortfolio.Market

  @doc false
  def num(nil), do: nil
  def num(n) when is_integer(n), do: n * 1.0
  def num(n) when is_float(n), do: n

  def num(s) when is_binary(s) do
    case Float.parse(s) do
      {f, _} -> f
      :error -> nil
    end
  end

  def num(_), do: nil

  defp pct(v), do: (f = num(v)) && f / 100

  defp datetime(nil), do: nil
  defp datetime(%DateTime{} = dt), do: dt

  defp datetime(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} ->
        dt

      _ ->
        case NaiveDateTime.from_iso8601(s) do
          {:ok, ndt} -> DateTime.from_naive!(ndt, "Etc/UTC")
          _ -> nil
        end
    end
  end

  defp date(nil), do: nil

  defp date(s) when is_binary(s) do
    case Date.from_iso8601(s) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp short(nil), do: "?"
  defp short(id), do: id |> to_string() |> String.slice(0, 8)
end
