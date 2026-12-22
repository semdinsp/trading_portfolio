defmodule TradingPortfolio.PlanTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.Evidence.Close
  alias TradingPortfolio.Plan

  @regime "normal|up"

  defp report(version_id, n_closes, n_sessions, mean, lcb_adj) do
    %{
      app: :trading_system,
      version_id: version_id,
      label_basis: "entry",
      r_unit: :stop_distance,
      overall: %{n_closes: n_closes, n_sessions: n_sessions, mean: mean},
      buckets: [
        %{
          regime: @regime,
          n_closes: n_closes,
          n_sessions: n_sessions,
          mean: mean,
          sd: 0.3,
          lcb95_adjusted: lcb_adj
        }
      ]
    }
  end

  defp paper(id, stage, report),
    do: %{
      app: :trading_system,
      version_id: id,
      name: id,
      stage: stage,
      report: report,
      r_unit: :stop_distance
    }

  defp live_closes(version_id, sessions, r) do
    for d <- 0..(sessions - 1), _ <- 1..2 do
      %Close{
        app: :trading_live,
        version_id: version_id,
        source_version_id: "p-live",
        session_date: Date.add(~D[2026-10-01], d),
        entry_regime: @regime,
        r: r,
        r_unit: :stop_distance
      }
    end
  end

  defp sources(paper_records, live_records) do
    %{
      trading_system: {:ok, %{records: paper_records}},
      trading_options_sim: {:error, "unreachable: connection refused"},
      trading_pairs: {:ok, %{records: []}},
      trading_live: {:ok, %{records: live_records, limits: %{}}},
      trading_signal: {:ok, %{label: @regime}},
      trading_risk: {:ok, %{value: 12_000.0, currency: "USD"}}
    }
  end

  test "with nothing eligible the plan is empty, and that is a normal answer" do
    plan =
      Plan.build(
        sources([paper("thin", :quarantine, report("thin", 5, 2, 2.0, 1.0))], []),
        @regime
      )

    assert plan.candidates == []
    assert plan.changes == []
    assert plan.not_listed == 1
  end

  test "discovery versions are never screened" do
    plan =
      Plan.build(sources([paper("d", :discovery, report("d", 40, 20, 0.5, 0.3))], []), @regime)

    assert plan.candidates == []
    assert plan.screening.versions_screened == 0
  end

  test "strong paper is a candidate, leaning is watch" do
    recs = [
      paper("s", :quarantine, report("s", 40, 20, 0.5, 0.3)),
      paper("l", :promoted, report("l", 40, 20, 0.5, -0.1))
    ]

    plan = Plan.build(sources(recs, []), @regime)

    assert [
             %{action: :candidate, record: %{version_id: "s"}},
             %{action: :watch, record: %{version_id: "l"}}
           ] = plan.candidates
  end

  test "a source that is down is named in health, never filled in" do
    plan = Plan.build(sources([], []), @regime)
    down = Enum.find(plan.health, &(&1.app == :trading_options_sim))
    assert down.status == :down
    assert down.error =~ "unreachable"
  end

  test "live and paper disagreeing on sign: Thin, no suggestion, both records shown" do
    live = %{
      app: :trading_live,
      version_id: "L",
      name: "L",
      source_version_id: "p-live",
      source_app: :trading_system,
      live?: true,
      active: true,
      closes: live_closes("L", 12, -0.4)
    }

    plan =
      Plan.build(
        sources([paper("p-live", :promoted, report("p-live", 40, 20, 0.5, 0.3))], [live]),
        @regime
      )

    [row] = plan.live
    assert row.level == :thin
    assert row.action == nil
    assert row.paper_cell.version_id == "p-live"
    assert row.live_cell.version_id == "L"
    assert Enum.any?(row.live_cell.reasons, &(&1 =~ "disagree on sign"))
    # The live version's paper record is not listed again as a candidate.
    assert plan.candidates == []
  end

  test "a live strategy that is negative everywhere is 'consider pausing'" do
    live = %{
      app: :trading_live,
      version_id: "L",
      name: "L",
      source_version_id: "p-live",
      source_app: :trading_system,
      live?: true,
      active: true,
      closes: live_closes("L", 12, -0.4)
    }

    plan =
      Plan.build(
        sources([paper("p-live", :promoted, report("p-live", 40, 20, -0.3, -0.5))], [live]),
        @regime
      )

    assert [%{action: :consider_pausing}] = plan.changes
  end

  defp live_rec(id, closes, extra \\ %{}) do
    Map.merge(
      %{
        app: :trading_live,
        version_id: id,
        name: id,
        source_version_id: "p-live",
        source_app: :trading_system,
        live?: true,
        active: true,
        closes: closes
      },
      extra
    )
  end

  test "a live strategy whose paper source is down gets no suggestion, with the reason" do
    srcs =
      sources([], [live_rec("L", live_closes("L", 12, 0.4))])
      |> Map.put(:trading_system, {:error, "unreachable"})

    [row] = Plan.build(srcs, @regime).live
    assert row.action == nil
    assert Enum.any?(row.notes, &(&1 =~ "trading_system down"))
  end

  test "trading_live down: live and changes are unknown, not empty, and a warning says so" do
    srcs =
      sources([paper("s", :quarantine, report("s", 40, 20, 0.5, 0.3))], [])
      |> Map.put(:trading_live, {:error, "unreachable"})

    plan = Plan.build(srcs, @regime)
    assert plan.live == nil
    assert plan.changes == nil
    assert Enum.any?(plan.warnings, &(&1 =~ "trading_live is down"))
  end

  test "a paper version is capped if any one of its live copies disagrees on sign" do
    agree = live_rec("L1", live_closes("L1", 12, 0.4), %{live?: false})
    disagree = live_rec("L2", live_closes("L2", 12, -0.4), %{live?: false})

    plan =
      Plan.build(
        sources([paper("p-live", :promoted, report("p-live", 40, 20, 0.5, 0.3))], [
          agree,
          disagree
        ]),
        @regime
      )

    assert plan.candidates == []
    assert plan.not_listed == 1
  end

  test "a stale regime label is flagged" do
    srcs =
      sources([], [])
      |> Map.put(:trading_signal, {:ok, %{label: @regime, session_date: ~D[2026-12-01]}})

    plan = Plan.build(srcs, @regime, now: ~U[2026-12-21 14:00:00Z])
    assert plan.regime_session_date == ~D[2026-12-01]
    assert Enum.any?(plan.warnings, &(&1 =~ "may be stale"))
  end

  test "live_fills :real drops simulated closes from the live evidence only" do
    real = live_closes("L", 12, 0.4)
    simulated = for c <- live_closes("L", 12, -0.9), do: %{c | simulated?: true}
    rec = live_rec("L", real ++ simulated, %{source_version_id: nil})

    all = Plan.build(sources([], [rec]), @regime)
    real_only = Plan.build(sources([], [rec]), @regime, live_fills: :real)

    assert all.live_fills == :all
    assert [%{live_cell: %{closes: 48, level: :negative}}] = all.live
    assert real_only.live_fills == :real
    assert [%{live_cell: %{closes: 24, level: :strong}}] = real_only.live
  end

  test "paper positive, live negative below the floor: diverging and never keep" do
    # 6 live closes: under the 20-close floor, so the level falls back to paper.
    live = live_rec("L", live_closes("L", 3, -0.4))

    plan =
      Plan.build(
        sources([paper("p-live", :promoted, report("p-live", 40, 20, 0.5, 0.3))], [live]),
        @regime
      )

    [row] = plan.live
    assert row.level == :strong
    assert row.diverging?
    assert row.action == nil
    assert Enum.any?(row.notes, &(&1 =~ "not confirming paper"))

    [json] = TradingPortfolio.PlanJSON.render(plan).live_now
    assert json.paper.version_id == "p-live"
    assert json.live.version_id == "L"
    assert json.combined.diverging
  end

  test "a last-session label is used, with a warning saying so" do
    srcs =
      sources([], [])
      |> Map.put(
        :trading_signal,
        {:ok, %{label: @regime, session_date: ~D[2026-12-19], source: :last_session}}
      )

    plan = Plan.build(srcs, @regime, now: ~U[2026-12-22 03:00:00Z])
    assert Enum.any?(plan.warnings, &(&1 =~ "last recorded session's label from 2026-12-19"))
  end

  test "there is a plan for every label" do
    alts = Plan.alternatives(sources([], []))
    assert map_size(alts) == 9
    assert Map.has_key?(alts, "stressed|down")
  end
end
