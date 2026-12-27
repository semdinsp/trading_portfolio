defmodule TradingPortfolio.PerformanceTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.Performance

  @today ~D[2026-12-26]

  defp plan(fit? \\ true) do
    rows = [
      %{"version_id" => "s", "level" => "strong", "regime_fit" => "fits"},
      %{"version_id" => "n", "level" => "negative", "regime_fit" => "off_regime"}
    ]

    %{"live_now" => if(fit?, do: rows, else: Enum.map(rows, &Map.delete(&1, "regime_fit")))}
  end

  defp result(date, plan_usd, opts \\ []) do
    %{
      session_date: date,
      counted: Keyword.get(opts, :counted, true),
      risk_unit: 10.0,
      plan_usd: plan_usd,
      actual_usd: Keyword.get(opts, :actual, 0.0),
      equal_usd: 0.0,
      trades: %{"session" => 3},
      strategies: [
        %{"version_id" => "s", "r_sum" => 2.0},
        %{"version_id" => "n", "r_sum" => -5.0}
      ]
    }
  end

  test "splits the last 30 days from all time, counted sessions only" do
    perf =
      Performance.build(
        [
          {plan(), "normal|up", result(~D[2026-12-23], 50.0, actual: -30.0)},
          {plan(), "calm|up", result(~D[2026-12-22], -20.0)},
          {plan(), "normal|up", result(~D[2026-12-21], 999.0, counted: false)},
          {plan(false), "calm|up", result(~D[2026-10-01], 10.0)}
        ],
        @today
      )

    assert perf.not_counted == 1
    assert perf.since == ~D[2026-11-26]
    assert Enum.map(perf.rows, & &1.session_date) == [~D[2026-12-23], ~D[2026-12-22]]

    assert %{sessions: 2, total: 30.0, per_session: 15.0, wins: 1, best: 50.0, worst: -20.0} =
             perf.last_30.plan

    assert %{sessions: 3, total: 40.0} = perf.all_time.plan

    assert %{sessions: 1, total: 50.0} = perf.by_regime["normal|up"].plan
    assert %{sessions: 2, total: -10.0, per_session: -5.0} = perf.by_regime["calm|up"].plan
    refute Map.has_key?(perf.by_regime, "stressed|down")
    assert perf.last_30.actual.total == -30.0
  end

  test "variants are scored from the stored plan; ones it can't score skip the session" do
    perf =
      Performance.build(
        [
          {plan(), "normal|up", result(~D[2026-12-23], 0.0)},
          {plan(false), "normal|up", result(~D[2026-12-22], 0.0)}
        ],
        @today
      )

    # strong today = "s" only: 2.0 R x 10 per session
    assert %{sessions: 2, total: 40.0} = perf.all_time[{:variant, :strong_today}]
    # everything running = s + n = -3 R x 10
    assert perf.all_time[{:variant, :all_running}].total == -60.0
    # skip off-regime needs regime fit: only the newer plan has it
    assert %{sessions: 1, total: 20.0} = perf.all_time[{:variant, :skip_off_regime}]
    assert hd(perf.rows).values[{:variant, :nothing}] == 0.0
  end

  test "no sessions: every plan has zero sessions and nil totals" do
    perf = Performance.build([], @today)
    assert perf.rows == []
    assert %{sessions: 0, total: nil, best: nil} = perf.all_time.plan
  end
end
