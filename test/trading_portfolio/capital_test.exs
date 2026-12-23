defmodule TradingPortfolio.CapitalTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.{Capital, Plan}
  alias TradingPortfolio.Capital.{Profile, Selection, Sizing}

  @regime "normal|up"

  @limits TradingPortfolio.Fixtures.limits()

  defp profile(attrs) do
    struct(
      %Profile{
        app: :trading_live,
        version_id: "v",
        name: "v",
        level: :strong,
        asset: :stock,
        family: "AAPL",
        side: :long_market,
        bucket: nil,
        multiplier: 1.0,
        unit_risk: 1.0,
        unit_notional: 100.0,
        max_traded_units: 100,
        blended_r: 0.3,
        lcb_r: 0.1,
        closes_per_session: 1.0,
        cost_hist_r: 0.0,
        trades: []
      },
      attrs
    )
  end

  describe "sizing (prompt test case)" do
    # One contract at $2,157, a 10% options notional cap, a 10% stop
    # ($215.70 at risk) and a 0.3% risk-per-trade limit.
    @contract [
      asset: :option,
      bucket: "options",
      unit_notional: 2157.0,
      unit_risk: 215.7,
      max_traded_units: 1
    ]

    test "needs $71,900, blocked by risk per trade; doesn't fit at $12k" do
      p = profile(@contract)

      assert {:no_fit, %{limit: :risk_per_trade, min_capital: 71_900.0}} =
               Sizing.size(p, 12_000, @limits)
    end

    test "the notional cap alone would need $21,570" do
      p = profile(@contract)
      caps = Sizing.caps(p, @limits)
      {_, v, pct} = Enum.find(caps, &match?({{:bucket_gross_notional, _}, _, _}, &1))
      assert_in_delta v / pct, 21_570.0, 0.01
    end

    test "fits as exactly one contract at $100k" do
      assert {:ok, %{units: 1}} = Sizing.size(profile(@contract), 100_000, @limits)
    end

    test "never more than 5x the largest traded size; above it fills are untested" do
      p = profile(unit_risk: 0.01, max_traded_units: 10)

      assert {:ok, %{units: 50, fills_untested: true, at_traded_cap: true}} =
               Sizing.size(p, 100_000, @limits)
    end
  end

  describe "bets" do
    test "two long puts on SPY and QQQ are one short-market bet" do
      assert Profile.family("SPY") == Profile.family("QQQ")

      spy =
        profile(
          version_id: "spy",
          name: "spy",
          family: Profile.family("SPY"),
          side: :short_market,
          unit_risk: 30.0
        )

      qqq =
        profile(
          version_id: "qqq",
          name: "qqq",
          family: Profile.family("QQQ"),
          side: :short_market,
          unit_risk: 30.0
        )

      cands =
        for p <- [spy, qqq] do
          {:ok, size} = Sizing.size(p, 12_000, @limits)
          {p, size, Selection.economics(p, size.units)}
        end

      result = Selection.choose(cands, 12_000, @limits)
      assert length(result.chosen) == 1
      assert [%{reason: reason}] = result.skipped
      assert reason =~ "same bet"
    end
  end

  test "a strategy that would break a bucket's open-risk cap is skipped" do
    # The options bucket allows 1% of $12k = $120 open risk. Two different
    # bets, $90 at risk each, held at the same time: $180.
    t0 = ~U[2026-12-21 15:00:00Z]

    trade = %{
      session_date: ~D[2026-12-21],
      entered_at: t0,
      exited_at: DateTime.add(t0, 3600),
      unit_notional: 10.0,
      unit_risk: 30.0,
      gross_per_unit: 5.0
    }

    cands =
      for {id, family} <- [{"a", "AAPL"}, {"b", "XOM"}] do
        p =
          profile(
            version_id: id,
            name: id,
            family: family,
            bucket: "options",
            unit_risk: 30.0,
            trades: [trade]
          )

        {p, %{units: 3, risk: 90.0}, Selection.economics(p, 3)}
      end

    result = Selection.choose(cands, 12_000, @limits)
    assert [{%{version_id: "a"}, _, _}] = result.chosen
    assert [%{profile: %{version_id: "b"}, reason: reason}] = result.skipped
    assert reason =~ "options bucket open risk limit (180 > 120)"
  end

  test "peak capital counts only trades that really overlapped" do
    t = fn from, to ->
      %{
        from: DateTime.from_naive!(from, "Etc/UTC"),
        to: DateTime.from_naive!(to, "Etc/UTC"),
        notional: 100.0
      }
    end

    apart = [
      t.(~N[2026-10-01 14:00:00], ~N[2026-10-01 15:00:00]),
      t.(~N[2026-10-01 16:00:00], ~N[2026-10-01 17:00:00])
    ]

    overlap = [
      t.(~N[2026-10-01 14:00:00], ~N[2026-10-01 16:00:00]),
      t.(~N[2026-10-01 15:00:00], ~N[2026-10-01 17:00:00])
    ]

    assert Selection.peak(apart, & &1.notional) == 100.0
    assert Selection.peak(overlap, & &1.notional) == 200.0
  end

  # --- end to end through Plan ----------------------------------------

  import TradingPortfolio.Fixtures, only: [closes: 3, sources: 1, live_record: 2]

  test "what-if limits apply to the calculation only; blank keeps trading_live's" do
    srcs = sources([live_record("a", 0.4)])
    plan = Plan.build(srcs, @regime)

    {:ok, base} = Capital.build(srcs, plan, 12_000)
    {:ok, doubled} = Capital.build(srcs, plan, 12_000, limits: %{risk_per_trade: 0.006})
    {:ok, kept} = Capital.build(srcs, plan, 12_000, limits: %{risk_per_trade: nil, buckets: %{}})

    [{_, s_base, _}] = base.chosen
    [{_, s_doubled, _}] = doubled.chosen
    assert s_doubled.units > s_base.units
    assert doubled.limits.risk_per_trade == 0.006
    assert kept.limits == base.limits
    # The sources themselves are untouched.
    assert {:ok, %{limits: %{risk_per_trade: 0.003}}} = srcs.trading_live
  end

  test "bucket caps can be edited by name" do
    l = Capital.with_overrides(@limits, %{buckets: %{"options" => %{max_open_risk: 0.05}}})
    assert [%{name: "options", max_open_risk: 0.05, max_gross_notional: 0.10}] = l.buckets
  end

  test "with no eligible strategies nothing fits and all capital is idle at every preset" do
    srcs = sources([live_record("neg", -0.3)])
    plan = Plan.build(srcs, @regime)
    {:ok, rows} = Capital.preset_table(srcs, plan)

    for row <- rows do
      assert row.fits == 0
      assert row.idle_capital == row.capital * 1.0
    end
  end

  test "raising capital from $12k to $250k never changes any evidence level" do
    srcs = sources([live_record("a", 0.4), live_record("b", 0.2)])
    plan = Plan.build(srcs, @regime)
    plan_levels = Map.new(plan.live, &{&1.record.version_id, &1.level})

    for c <- [12_000, 25_000, 50_000, 100_000, 250_000] do
      {:ok, view} = Capital.build(srcs, plan, c)

      considered =
        Enum.map(view.chosen, &elem(&1, 0)) ++
          Enum.map(view.no_fit, & &1.profile) ++ Enum.map(view.skipped, & &1.profile)

      for p <- considered, do: assert(p.level == plan_levels[p.version_id])
    end

    # And the plan itself takes no capital at all.
    assert Plan.build(srcs, @regime) |> Map.take([:live, :candidates]) ==
             Map.take(plan, [:live, :candidates])
  end

  test "a strong live strategy is sized, with expected and lower-bound dollars" do
    srcs = sources([live_record("a", 0.4)])
    plan = Plan.build(srcs, @regime)
    {:ok, view} = Capital.build(srcs, plan, 100_000)

    assert [{%Profile{version_id: "a"}, size, econ}] = view.chosen
    assert size.units >= 1
    assert econ.expected > 0
    assert is_number(econ.lower)
    assert view.totals.idle_capital >= 0
    assert view.label == "simulated from past results"
  end

  test "the MCP JSON names the blended mean blended_mean_r in both the plan and the capital set" do
    srcs = sources([live_record("a", 0.4)])
    plan = Plan.build(srcs, @regime)
    {:ok, view} = Capital.build(srcs, plan, 100_000)

    json =
      Jason.encode!(%{
        plan: TradingPortfolio.PlanJSON.render(plan),
        capital: TradingPortfolio.CapitalJSON.render(view)
      })

    decoded = Jason.decode!(json)

    assert [%{"blended_mean_r" => r}] = decoded["capital"]["set"]
    assert is_number(r)
    assert json =~ ~s("blended_mean_r")
    refute json =~ "shrunk"
    refute json =~ ~s("expected_r")
  end

  test "the capital set shows the plan's decision level, not the live record's" do
    # Live below the floor (6 closes) falls back to a Strong paper record.
    rec = %{live_record("a", 0.4) | closes: closes("a", 3, 0.4), source_version_id: "p"}

    paper = %{
      app: :trading_system,
      version_id: "p",
      name: "p",
      stage: :promoted,
      r_unit: :stop_distance,
      report: %{
        app: :trading_system,
        version_id: "p",
        label_basis: "entry",
        r_unit: :stop_distance,
        window: %{"start" => "2026-10-01"},
        overall: %{n_closes: 40, n_sessions: 20, mean: 0.5},
        buckets: [
          %{
            regime: @regime,
            n_closes: 40,
            n_sessions: 20,
            mean: 0.5,
            sd: 0.3,
            lcb95_adjusted: 0.3
          }
        ]
      }
    }

    srcs = sources([rec]) |> Map.put(:trading_system, {:ok, %{records: [paper]}})
    plan = Plan.build(srcs, @regime)
    assert [%{level: :strong, live_cell: %{level: :thin}}] = plan.live

    {:ok, view} = Capital.build(srcs, plan, 100_000)
    assert [{%Profile{level: :strong}, _, _}] = view.chosen
  end

  test "trading_live down: no capital view, said plainly" do
    srcs = sources([]) |> Map.put(:trading_live, {:error, "unreachable"})
    assert {:error, msg} = Capital.build(srcs, Plan.build(srcs, @regime), 12_000)
    assert msg =~ "trading_live is down"
  end

  test "Now is net liquidation in USD; a non-USD figure with no rate falls back to the setting" do
    assert %{value: 12_000.0, source: :trading_risk, note: nil} = Capital.now_capital(sources([]))

    cad = sources([]) |> Map.put(:trading_risk, {:ok, %{value: 16_000.0, currency: "CAD"}})
    now = Capital.now_capital(cad)
    assert now.source == :setting
    assert Enum.any?(now.warnings, &(&1 =~ "no CAD to USD rate"))

    nil_rate = put_in_risk(%{value: 16_000.0, currency: "CAD", usd_rate: nil})
    assert Capital.now_capital(nil_rate).source == :setting
  end

  test "a non-USD figure is converted with trading_risk's rate, and the sum is shown" do
    at = ~U[2026-12-23 04:40:39Z]

    srcs =
      put_in_risk(%{
        value: 12_058.59,
        currency: "CAD",
        usd_rate: 0.69702,
        fx_as_of: DateTime.to_iso8601(at)
      })

    now = Capital.now_capital(srcs, at)
    assert now.source == :trading_risk
    assert_in_delta now.value, 12_058.59 * 0.69702, 1.0e-6

    assert now.note ==
             "net liquidation 12059 CAD × 0.69702 USD/CAD = 8405 USD (rate as of 2026-12-23)"

    refute Enum.any?(now.warnings, &(&1 =~ "rate"))

    stale = Capital.now_capital(srcs, DateTime.add(at, 6, :day))
    assert stale.value == now.value
    assert Enum.any?(stale.warnings, &(&1 =~ "CAD to USD rate is 6 days old"))
  end

  defp put_in_risk(nl), do: sources([]) |> Map.put(:trading_risk, {:ok, nl})

  test "account_equity more than 10% from Now is warned" do
    srcs =
      sources([])
      |> put_in(
        [:trading_live],
        {:ok, %{records: [], limits: %{@limits | account_equity: 7_000.0}}}
      )

    assert Enum.any?(Capital.now_capital(srcs).warnings, &(&1 =~ "account_equity"))
  end
end
