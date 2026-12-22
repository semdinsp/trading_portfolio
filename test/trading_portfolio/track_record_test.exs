defmodule TradingPortfolio.TrackRecordTest do
  use TradingPortfolio.DataCase, async: false

  alias TradingPortfolio.{Alerts, Fixtures, Repo, Schedule, Snapshots, TrackRecord}
  alias TradingPortfolio.TrackRecord.{SessionResult, StoredPlan}

  @d ~D[2026-10-05]

  defp ny(date, time), do: DateTime.new!(date, time, "America/New_York")

  # A stored plan as it reads back from the database (string-keyed JSON).
  defp stored(overrides \\ %{}) do
    Map.merge(
      %{
        session_date: @d,
        live_fills: "all",
        live_up: true,
        capitals: [
          %{
            "kind" => "now",
            "capital" => 12_000.0,
            "risk_unit" => 36.0,
            "set" => [
              %{
                "app" => "trading_live",
                "version_id" => "a",
                "units" => 2,
                "cost_round_trip" => 1.0
              }
            ]
          },
          %{"kind" => "target", "capital" => 100_000.0, "risk_unit" => 300.0, "set" => []}
        ],
        eligible: [
          %{"app" => "trading_live", "version_id" => "a"},
          %{"app" => "trading_live", "version_id" => "b"},
          %{"app" => "trading_system", "version_id" => "p"}
        ]
      },
      overrides
    )
  end

  defp records do
    [
      Fixtures.live_record("a", 0.5),
      Fixtures.live_record("b", -0.2),
      # Running but not eligible.
      Fixtures.live_record("c", 1.0)
    ]
  end

  describe "evaluate/2" do
    test "compares the four at the same dollars at risk per trade" do
      assert {:ok, r} = TrackRecord.evaluate(stored(), Fixtures.sources(records()))

      # Two closes per strategy on the session; risk unit $36.
      assert_in_delta r.plan_usd, 2 * 0.5 * 36, 1.0e-9
      assert_in_delta r.equal_usd, 2 * (0.5 - 0.2) * 36, 1.0e-9
      assert_in_delta r.actual_usd, 2 * (0.5 - 0.2 + 1.0) * 36, 1.0e-9
      assert r.counted
      assert r.trades == %{"session" => 6, "plan" => 2, "eligible" => 4, "unpriced_at_size" => 0}

      # At the plan's own size: (gross 7.0 / 10 units) x 2 units - $1 cost, per trade.
      assert_in_delta r.plan_at_size_usd, 2 * (0.7 * 2 - 1.0), 1.0e-9
      assert_in_delta r.actual_at_size_usd, 2 * (5.0 - 2.0 + 10.0), 1.0e-9
      assert r.target_usd == 0.0

      assert Enum.any?(r.notes, &(&1 =~ "1 eligible paper candidate(s) not measured"))

      assert %{"in_plan" => true, "eligible" => true, "trades" => 2} =
               Enum.find(r.strategies, &(&1["version_id"] == "a"))

      assert %{"in_plan" => false, "eligible" => false} =
               Enum.find(r.strategies, &(&1["version_id"] == "c"))
    end

    test "only trades entered in the stored plan's session count" do
      assert {:ok, r} =
               TrackRecord.evaluate(
                 stored(%{session_date: ~D[2027-01-04]}),
                 Fixtures.sources(records())
               )

      assert r.trades["session"] == 0 and r.plan_usd == 0.0
    end

    test "with live_fills real, simulated fills are left out" do
      [a | rest] = records()
      a = %{a | closes: Enum.map(a.closes, &%{&1 | simulated?: true})}

      assert {:ok, r} =
               TrackRecord.evaluate(stored(%{live_fills: "real"}), Fixtures.sources([a | rest]))

      assert r.plan_usd == 0.0
      assert r.trades["session"] == 4
    end

    test "nothing fit at Now means following the plan was nothing on" do
      [now, target] = stored().capitals

      assert {:ok, r} =
               TrackRecord.evaluate(
                 stored(%{capitals: [%{now | "set" => []}, target]}),
                 Fixtures.sources(records())
               )

      assert r.plan_usd == 0.0 and r.counted
      assert Enum.any?(r.notes, &(&1 =~ "nothing fit at Now"))
    end

    test "a plan built while trading_live was down is measured but not counted" do
      [now, target] = stored().capitals

      assert {:ok, r} =
               TrackRecord.evaluate(
                 stored(%{
                   live_up: false,
                   capitals: [Map.merge(now, %{"risk_unit" => nil, "error" => "down"}), target]
                 }),
                 Fixtures.sources(records())
               )

      refute r.counted
    end

    test "trading_live down at measurement time is an error, not a zero" do
      srcs = Fixtures.sources([], %{trading_live: {:error, "timeout"}})
      assert {:error, "trading_live is down"} = TrackRecord.evaluate(stored(), srcs)
    end
  end

  describe "summary/1" do
    defp result(plan, actual, equal, counted \\ true),
      do: %{plan_usd: plan, actual_usd: actual, equal_usd: equal, counted: counted}

    test "unproven below 20 sessions, however good" do
      s = TrackRecord.summary(for _ <- 1..19, do: result(10.0, 1.0, 1.0))
      assert s.status == :unproven
      assert s.reasons == ["19 of 20 sessions"]
    end

    test "ahead of all three over 20 sessions" do
      s = TrackRecord.summary(for _ <- 1..20, do: result(10.0, 1.0, 1.0))
      assert s.status == :beats_all and s.reasons == []
      assert s.totals == %{plan: 200.0, actual: 20.0, equal: 20.0, nothing: 0.0}
      assert s.per_session.plan == 10.0
    end

    test "20 sessions but behind one alternative stays unproven, with the reason" do
      s = TrackRecord.summary(for _ <- 1..20, do: result(1.0, 0.5, 2.0))
      assert s.status == :unproven
      assert ["not ahead of everything eligible switched on equally (-$20.00)"] = s.reasons
    end

    test "a plan identical to everything eligible says so instead of a $0 shortfall" do
      s = TrackRecord.summary(for _ <- 1..20, do: result(2.0, 1.0, 2.0))
      assert s.status == :unproven
      assert [reason] = s.reasons
      assert reason =~ "identical to everything eligible"
    end

    test "losing overall is not ahead of nothing on" do
      s = TrackRecord.summary(for _ <- 1..20, do: result(-1.0, -5.0, -5.0))
      assert s.status == :unproven
      assert Enum.any?(s.reasons, &(&1 =~ "nothing on"))
      assert s.worst_plan_session == -1.0
    end

    test "sessions not counted don't count toward 20 or the totals" do
      results = for(_ <- 1..20, do: result(10.0, 1.0, 1.0)) ++ [result(-999.0, 0.0, 0.0, false)]
      s = TrackRecord.summary(results)
      assert s.sessions == 20 and s.not_counted == 1 and s.totals.plan == 200.0
    end
  end

  describe "storing and measuring" do
    setup do
      srcs = Fixtures.sources(records())
      {:ok, run} = Snapshots.record(srcs, "pre_open", now: ny(@d, ~T[08:45:00]))
      %{run: run}
    end

    test "the morning plan is stored once, at Now, Target and every preset", %{run: run} do
      assert {:ok, %StoredPlan{} = sp} = TrackRecord.store_plan(run, Snapshots.sources(run))

      assert sp.session_date == @d
      assert sp.regime_label == Fixtures.regime()
      assert sp.rules_version == TradingPortfolio.Rules.version()
      assert sp.live_up

      kinds = Enum.map(sp.capitals, & &1["kind"])
      assert ["now", "target" | presets] = kinds
      assert length(presets) == length(TradingPortfolio.Capital.presets())
      assert Enum.all?(sp.capitals, &is_number(&1["risk_unit"]))

      # Stored once per session; never edited.
      assert {:error, %Ecto.Changeset{}} = TrackRecord.store_plan(run, Snapshots.sources(run))

      assert_raise Postgrex.Error, ~r/append-only|refuse|not allowed|cannot/i, fn ->
        Repo.update_all(StoredPlan, set: [regime_label: "stressed|down"])
      end
    end

    test "a snapshot taken at or after the open never becomes a stored plan" do
      {:ok, late} =
        Snapshots.record(Fixtures.sources(records()), "pre_open", now: ny(@d, ~T[09:30:00]))

      assert {:skip, :after_open} = TrackRecord.store_plan(late, Snapshots.sources(late))
      assert TrackRecord.stored_plan(@d) == nil
    end

    test "no regime label means no plan to store" do
      {:ok, run} =
        Snapshots.record(Fixtures.sources([], %{trading_signal: {:error, "down"}}), "pre_open",
          now: ny(@d, ~T[08:45:00])
        )

      if is_nil(run.regime_label),
        do:
          assert({:skip, :no_regime_label} = TrackRecord.store_plan(run, Snapshots.sources(run)))
    end

    test "a session is measured at a later session's close, once", %{run: run} do
      {:ok, _} = TrackRecord.store_plan(run, Snapshots.sources(run))

      {:ok, same_day} =
        Snapshots.record(Fixtures.sources(records()), "post_close", now: ny(@d, ~T[16:15:00]))

      assert [] = TrackRecord.finalize_due(same_day, Snapshots.sources(same_day), @d)

      next = Date.add(@d, 1)

      {:ok, evening} =
        Snapshots.record(Fixtures.sources(records()), "post_close", now: ny(next, ~T[16:15:00]))

      assert [%SessionResult{} = r] =
               TrackRecord.finalize_due(evening, Snapshots.sources(evening), next)

      assert r.session_date == @d and r.run_id == evening.id
      assert [] = TrackRecord.finalize_due(evening, Snapshots.sources(evening), next)

      assert_raise Postgrex.Error, fn ->
        Repo.update_all(SessionResult, set: [plan_usd: 1.0e6])
      end
    end

    test "trading_live down at the close leaves the session for the next close", %{run: run} do
      {:ok, _} = TrackRecord.store_plan(run, Snapshots.sources(run))
      next = Date.add(@d, 1)
      down = Fixtures.sources([], %{trading_live: {:error, "timeout"}})
      {:ok, evening} = Snapshots.record(down, "post_close", now: ny(next, ~T[16:15:00]))

      assert [] = TrackRecord.finalize_due(evening, Snapshots.sources(evening), next)
      assert TrackRecord.results() == []
    end

    test "record/1 shows today's result as provisional until it's stored", %{run: run} do
      {:ok, _} = TrackRecord.store_plan(run, Snapshots.sources(run), now: run.taken_at)

      {:ok, _} =
        Snapshots.record(Fixtures.sources(records()), "post_close", now: ny(@d, ~T[16:15:00]))

      rec = TrackRecord.record(today: @d)
      assert rec.provisional.session_date == @d
      assert rec.results == [] and rec.summary.sessions == 0
    end
  end

  describe "schedule" do
    test "pre_open stores the plan; post_close next session stores its result" do
      fetch = fn -> Fixtures.sources(records()) end
      assert {:ok, _} = Schedule.pre_open(now: ny(@d, ~T[08:45:00]), fetch_all: fetch)
      assert %StoredPlan{} = TrackRecord.stored_plan(@d)

      next = Date.add(@d, 1)
      assert {:ok, _} = Schedule.post_close(now: ny(next, ~T[16:15:00]), fetch_all: fetch)
      assert [%SessionResult{session_date: @d}] = TrackRecord.results()
    end
  end

  describe "alerts" do
    test "the morning text names the label, the Now set with full ids, and the verdict" do
      srcs = Fixtures.sources(records())
      {:ok, run} = Snapshots.record(srcs, "pre_open", now: ny(@d, ~T[08:45:00]))
      {:ok, sp} = TrackRecord.store_plan(run, Snapshots.sources(run))

      {title, body} = Alerts.morning_text(sp, TrackRecord.summary([]))
      assert title == "plan for Mon 05 Oct (#{Fixtures.regime()})"
      assert body =~ "Label #{Fixtures.regime()}"
      assert body =~ "Track record: unproven (0 of 20 sessions)."
      assert body =~ "Simulated from past results."
      refute body =~ ~r/\bedge\b/i

      now = Enum.find(sp.capitals, &(&1["kind"] == "now"))

      for s <- now["set"], do: assert(body =~ "#{s["app"]} #{s["version_id"]}")
    end

    test "the morning alert counts Strong paper candidates only" do
      sp = %{
        session_date: @d,
        regime_label: "normal|up",
        capitals: [
          %{
            "kind" => "now",
            "capital" => 12_000.0,
            "set" => [],
            "expected_usd_per_session" => 0.0
          }
        ],
        plan: %{
          "live_now" => [],
          "paper_candidates" => [
            %{"action" => "candidate"},
            %{"action" => "candidate"},
            %{"action" => "watch"}
          ]
        }
      }

      {_title, body} = Alerts.morning_text(sp, TrackRecord.summary([]))
      assert body =~ "Paper candidates (Strong): 2."
      assert body =~ "Nothing fits at Now ($12,000)"
    end

    test "a day with no stored plan is alerted, and says it won't count" do
      {title, body} = Alerts.no_plan_text(@d, :no_regime_label)
      assert title == "no plan stored for Mon 05 Oct"
      assert body =~ "trading_signal gave no regime label"
      assert body =~ "won't count"
    end

    test "the switched text keeps the morning plan as the judged one" do
      {title, body} = Alerts.switched_text(%{label: "stressed|down", morning_label: "normal|up"})
      assert title == "label switched to stressed|down"
      assert body =~ "The morning plan stays the one judged"
    end

    test "a failing sender never raises" do
      Application.put_env(:trading_portfolio, :alerts_enabled, true)
      on_exit(fn -> Application.put_env(:trading_portfolio, :alerts_enabled, false) end)

      test = self()
      ok = fn level, title, _body, _opts -> send(test, {:sent, level, title}) && {:ok, []} end
      assert :ok = Alerts.switched(%{label: "x", morning_label: "y"}, send: ok)
      assert_receive {:sent, :info, "trading_portfolio: label switched to x"}

      assert :ok =
               Alerts.switched(%{label: "x", morning_label: "y"},
                 send: fn _, _, _, _ -> raise "boom" end
               )

      assert :ok =
               Alerts.switched(%{label: "x", morning_label: "y"},
                 send: fn _, _, _, _ -> {:error, :nope} end
               )
    end
  end
end
