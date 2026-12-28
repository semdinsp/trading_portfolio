defmodule TradingPortfolioWeb.PortfolioLive.ViewTest do
  use ExUnit.Case, async: true

  alias TradingPortfolioWeb.PortfolioLive.{LimitsForm, View}

  defp ny(date, time), do: DateTime.new!(date, time, "America/New_York")
  # 2026-12-21 is a Monday.
  defp run(taken_at), do: %{taken_at: taken_at}

  describe "stale/3" do
    test "a trading day after 08:50 with no snapshot from today says the run hasn't happened" do
      note =
        View.stale(
          run(ny(~D[2026-12-18], ~T[16:15:00])),
          ny(~D[2026-12-21], ~T[09:00:00]),
          ~D[2026-12-21]
        )

      assert note =~ "the 08:45 run has not happened"
    end

    test "before 08:50 yesterday's snapshot is not called missing" do
      assert View.stale(
               run(ny(~D[2026-12-21], ~T[08:45:00])),
               ny(~D[2026-12-21], ~T[08:49:00]),
               ~D[2026-12-21]
             ) ==
               nil
    end

    test "during market hours, two missed 15-minute runs are called out" do
      at = &ny(~D[2026-12-21], &1)
      stale = &View.stale(run(at.(&1)), at.(&2), ~D[2026-12-21])

      assert stale.(~T[10:00:00], ~T[14:00:00]) =~ "15-minute snapshots have stopped"
      assert stale.(~T[10:00:00], ~T[10:30:00]) == nil
      assert stale.(~T[08:45:00], ~T[10:00:00]) == nil
      assert stale.(~T[16:15:00], ~T[18:00:00]) == nil
    end

    test "a snapshot older than a day on a non-trading day is called old" do
      note =
        View.stale(
          run(ny(~D[2026-12-24], ~T[16:15:00])),
          ny(~D[2026-12-25], ~T[18:00:00]),
          ~D[2026-12-25]
        )

      assert note =~ "hours old"
    end
  end

  test "clock/2 names the day only when it isn't today" do
    now = ny(~D[2026-12-28], ~T[10:21:00])
    assert View.clock(~U[2026-12-28 15:10:00Z], now) == "10:10 ET"
    assert View.clock(ny(~D[2026-12-29], ~T[08:45:00]), now) == "Tue 29 Dec 08:45 ET"
  end

  test "each source's tile states what it supplied" do
    assert View.health_fact(:trading_pairs, {:ok, %{records: []}}, nil) == "0 on paper"
    assert View.supplied_nothing?({:ok, %{records: []}})
    refute View.supplied_nothing?({:ok, %{records: [%{}]}})

    risk = {:ok, %{value: 12_046.0, currency: "CAD"}}

    assert View.health_fact(:trading_risk, risk, %{source: :trading_risk, value: 8396.2}) ==
             "$8,396 (CAD)"

    # Now came from the setting, not trading_risk: show the raw figure.
    assert View.health_fact(:trading_risk, risk, %{source: :setting, value: 12_000}) ==
             "12046 CAD"

    assert View.health_fact(:trading_signal, {:error, "down"}, nil) == "ok"
  end

  test "the fallback note goes once the after-the-open check has a live label" do
    note = "no live regime label yet (trading_signal hasn't evaluated one this session): x"
    plan = %{warnings: [note, "trading_live is down"]}

    assert View.plan_warnings(plan, nil) == [note, "trading_live is down"]
    assert View.plan_warnings(plan, %{status: "unconfirmed"}) == [note, "trading_live is down"]
    assert View.plan_warnings(plan, %{status: "confirmed"}) == ["trading_live is down"]
    assert View.plan_warnings(plan, %{status: "switched"}) == ["trading_live is down"]
    assert View.plan_warnings(nil, nil) == []

    tile = {:ok, %{label: "normal|up", source: :last_change}}
    assert View.health_fact(:trading_signal, tile, nil) == "normal|up (last known)"
  end

  test "the plan heading says whether the plan was confirmed, switched or is an alternative" do
    t = ~U[2026-12-24 14:30:00Z]

    assert View.plan_heading("stressed|down", %{status: "confirmed"}) ==
             {"Alternative plan: stressed|down", {"info", "not today's plan"}}

    assert View.plan_heading(nil, %{status: "confirmed", evaluated_at: t}) ==
             {"Today's plan", {"success", "confirmed 09:30 ET"}}

    assert View.plan_heading(nil, %{status: "switched", evaluated_at: t, morning_label: "calm|up"}) ==
             {"Today's plan (switched)", {"warning", "switched 09:30 ET · was calm|up"}}

    assert View.plan_heading(nil, %{status: "unconfirmed"}) ==
             {"Today's plan", {"warning", "unconfirmed"}}

    assert View.plan_heading(nil, nil) == {"Today's plan", {"base-content", "morning label"}}
  end

  test "running strategies outside the plan are listed after those that fit" do
    row = fn id, fit -> %{record: %{version_id: id, live?: true}, fit: fit} end

    plan = %{
      live: [row.("a", :off_regime), row.("b", :fits), row.("c", :unproven), row.("d", :fits)]
    }

    assert Enum.map(View.plan_rows(plan), & &1.record.version_id) == ~w(b d a c)
    assert View.outside_plan?(row.("a", :off_regime))
    refute View.outside_plan?(row.("b", :fits))
  end

  test "limit names in words" do
    assert View.limit_text({:bucket_open_risk, "options"}) == "options bucket open risk"
    assert View.limit_text(:risk_per_trade) == "risk per trade"
  end

  describe "LimitsForm" do
    test "money and percent inputs: separators allowed, anything else blank" do
      assert LimitsForm.positive("$25,000") == 25_000.0
      assert LimitsForm.positive("-5") == nil
      assert LimitsForm.positive("abc") == nil
      assert LimitsForm.positive(nil) == nil
    end

    test "percent strings become fractions; blank keeps trading_live's value" do
      form = %{
        "risk_per_trade" => "0.5",
        "max_open_risk" => "",
        "buckets" => %{"options" => %{"max_open_risk" => "2"}}
      }

      limits = LimitsForm.parse_limits(form)
      assert limits.risk_per_trade == 0.005
      assert limits.max_open_risk == nil
      assert limits.buckets["options"].max_open_risk == 0.02
    end

    test "an odd payload is cleaned to the shape the form renders" do
      cleaned =
        LimitsForm.clean_limit_form(%{
          "risk_per_trade" => %{"x" => 1},
          "buckets" => "nope",
          "evil" => "1"
        })

      assert cleaned == %{"buckets" => %{}}
    end
  end
end
