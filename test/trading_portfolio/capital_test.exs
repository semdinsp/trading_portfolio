defmodule TradingPortfolio.CapitalTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.{Capital, Plan}
  alias TradingPortfolio.Capital.{Profile, Selection, Sizing}
  alias TradingPortfolio.Evidence.Close

  @regime "normal|up"

  @limits %{
    account_equity: 12_000.0,
    risk_per_trade: 0.003,
    max_open_risk: 0.02,
    max_gross_notional: 1.0,
    buckets: [%{name: "options", max_open_risk: 0.01, max_gross_notional: 0.10}],
    strategy_exposures: %{}
  }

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
        shrunk_r: 0.3,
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

  defp closes(id, sessions, r) do
    for d <- 0..(sessions - 1), k <- 0..1 do
      entered =
        DateTime.new!(Date.add(~D[2026-10-01], d), ~T[14:00:00], "Etc/UTC")
        |> DateTime.add(k * 3600)

      %Close{
        app: :trading_live,
        version_id: id,
        source_version_id: nil,
        session_date: Date.add(~D[2026-10-01], d),
        entry_regime: @regime,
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

  defp sources(live_records) do
    %{
      trading_system: {:ok, %{records: []}},
      trading_options_sim: {:ok, %{records: []}},
      trading_pairs: {:ok, %{records: []}},
      trading_live: {:ok, %{records: live_records, limits: @limits}},
      trading_signal: {:ok, %{label: @regime}},
      trading_risk: {:ok, %{value: 12_000.0, currency: "USD"}}
    }
  end

  defp live(id, r),
    do: %{
      app: :trading_live,
      version_id: id,
      name: id,
      source_version_id: nil,
      source_app: nil,
      live?: true,
      active: true,
      closes: closes(id, 12, r)
    }

  test "with no eligible strategies nothing fits and all capital is idle at every preset" do
    srcs = sources([live("neg", -0.3)])
    plan = Plan.build(srcs, @regime)
    {:ok, rows} = Capital.preset_table(srcs, plan)

    for row <- rows do
      assert row.fits == 0
      assert row.idle_capital == row.capital * 1.0
    end
  end

  test "raising capital from $12k to $250k never changes any evidence level" do
    srcs = sources([live("a", 0.4), live("b", 0.2)])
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
    srcs = sources([live("a", 0.4)])
    plan = Plan.build(srcs, @regime)
    {:ok, view} = Capital.build(srcs, plan, 100_000)

    assert [{%Profile{version_id: "a"}, size, econ}] = view.chosen
    assert size.units >= 1
    assert econ.expected > 0
    assert is_number(econ.lower)
    assert view.totals.idle_capital >= 0
    assert view.label == "simulated from past results"
  end

  test "the capital set shows the plan's decision level, not the live record's" do
    # Live below the floor (6 closes) falls back to a Strong paper record.
    rec = %{live("a", 0.4) | closes: closes("a", 3, 0.4), source_version_id: "p"}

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

  test "Now is net liquidation in USD; a non-USD figure falls back to the setting with a warning" do
    assert %{value: 12_000.0, source: :trading_risk} = Capital.now_capital(sources([]))

    cad = sources([]) |> Map.put(:trading_risk, {:ok, %{value: 16_000.0, currency: "CAD"}})
    now = Capital.now_capital(cad)
    assert now.source == :setting
    assert Enum.any?(now.warnings, &(&1 =~ "no FX rate"))
  end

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
