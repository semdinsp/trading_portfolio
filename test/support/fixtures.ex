defmodule TradingPortfolio.Fixtures do
  @moduledoc "Source maps shaped like `Fetcher.fetch_all/0`'s result, for tests."

  alias TradingPortfolio.Evidence.Close

  @regime "normal|up"

  def regime, do: @regime

  def limits,
    do: %{
      account_equity: 12_000.0,
      risk_per_trade: 0.003,
      max_open_risk: 0.02,
      max_gross_notional: 1.0,
      buckets: [%{name: "options", max_open_risk: 0.01, max_gross_notional: 0.10}],
      strategy_exposures: %{}
    }

  @doc "Two closes per session for `sessions` sessions, each with R `r`, in `regime`."
  def closes(id, sessions, r, regime \\ @regime) do
    for d <- 0..(sessions - 1), k <- 0..1 do
      entered =
        DateTime.new!(Date.add(~D[2026-10-01], d), ~T[14:00:00], "Etc/UTC")
        |> DateTime.add(k * 3600)

      %Close{
        app: :trading_live,
        version_id: id,
        source_version_id: nil,
        session_date: Date.add(~D[2026-10-01], d),
        entry_regime: regime,
        r: r,
        r_unit: :stop_distance,
        quantity: 10.0,
        multiplier: 1.0,
        entry_price: 50.0,
        risk_dollars: 10.0,
        pnl_gross: r * 10.0 + 2.0,
        pnl_net: r * 10.0,
        entered_at: entered,
        exited_at: DateTime.add(entered, 1800)
      }
    end
  end

  def sources(live_records, overrides \\ %{}) do
    Map.merge(
      %{
        trading_system: {:ok, %{records: []}},
        trading_options_sim: {:ok, %{records: []}},
        trading_pairs: {:ok, %{records: []}},
        trading_live: {:ok, %{records: live_records, limits: limits()}},
        trading_signal: {:ok, %{label: @regime, session_date: ~D[2026-12-21], source: :current}},
        trading_risk: {:ok, %{value: 12_000.0, currency: "USD"}}
      },
      overrides
    )
  end

  def live_record(id, r, regime \\ @regime),
    do: %{
      app: :trading_live,
      version_id: id,
      name: id,
      source_version_id: nil,
      source_app: nil,
      live?: true,
      mode: :simulated,
      active: true,
      closes: closes(id, 12, r, regime)
    }
end
