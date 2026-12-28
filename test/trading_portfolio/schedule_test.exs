defmodule TradingPortfolio.ScheduleTest do
  use TradingPortfolio.DataCase, async: false

  alias TradingPortfolio.{RegimeChecks, Schedule, Snapshots}
  alias TradingPortfolio.Fixtures

  # December: New York is UTC-5. 2026-12-21 is a Monday.
  defp ny(date, time), do: DateTime.new!(date, time, "America/New_York")
  @monday ~D[2026-12-21]

  defp current(label, opts \\ []),
    do:
      {:ok,
       %{
         label: label,
         session_date: Keyword.get(opts, :session_date, @monday),
         evaluated_at: Keyword.get(opts, :evaluated_at, ny(@monday, ~T[09:35:00])),
         source: Keyword.get(opts, :source, :current)
       }}

  describe "trading days" do
    test "weekdays that aren't NYSE holidays" do
      assert Schedule.trading_day?(@monday)
      refute Schedule.trading_day?(~D[2026-12-19]), "Saturday"
      refute Schedule.trading_day?(~D[2026-12-25]), "Christmas"
    end
  end

  describe "decide/3 after the open" do
    defp at, do: ny(~D[2026-12-21], ~T[09:36:00])

    test "same label as the morning plan: confirmed" do
      assert {"confirmed", "normal|up", %DateTime{}} =
               Schedule.decide("normal|up", current("normal|up"), at())
    end

    test "a different label: switched to it" do
      assert {"switched", "stressed|down", _} =
               Schedule.decide("normal|up", current("stressed|down"), at())
    end

    test "no label for today yet: wait until 09:45, then unconfirmed" do
      none = {:error, "trading_signal returned no regime label"}
      assert :wait = Schedule.decide("normal|up", none, at())

      assert {"unconfirmed", "normal|up", nil} =
               Schedule.decide("normal|up", none, ny(@monday, ~T[09:45:00]))
    end

    test "yesterday's label, the last-session fallback, or a pre-open evaluation never confirms" do
      for c <- [
            current("normal|up", session_date: ~D[2026-12-18]),
            current("normal|up", source: :last_session),
            current("normal|up", evaluated_at: ny(@monday, ~T[09:10:00]))
          ] do
        assert :wait = Schedule.decide("normal|up", c, at())
      end
    end
  end

  describe "pre_open/1 and confirm/1" do
    test "pre_open stores a pre_open snapshot on a trading day, and skips a holiday" do
      fetch = fn -> Fixtures.sources([]) end
      Schedule.subscribe()

      assert {:ok, run} = Schedule.pre_open(now: ny(@monday, ~T[08:45:00]), fetch_all: fetch)
      assert run.kind == "pre_open"
      assert run.regime_label == "normal|up"
      assert_receive {:portfolio_updated, {:snapshot, _}}

      assert {:skip, :not_a_trading_day} =
               Schedule.pre_open(now: ny(~D[2026-12-25], ~T[08:45:00]), fetch_all: fetch)
    end

    test "a pre_open run after 09:30 stores no plan and sends the no-plan alert" do
      Application.put_env(:trading_portfolio, :alerts_enabled, true)
      on_exit(fn -> Application.put_env(:trading_portfolio, :alerts_enabled, false) end)
      test_pid = self()

      send_fn = fn _level, title, _body, _opts ->
        send(test_pid, {:alert, title})
        {:ok, :sent}
      end

      assert {:ok, _run} =
               Schedule.pre_open(
                 now: ny(@monday, ~T[09:40:00]),
                 fetch_all: fn -> Fixtures.sources([]) end,
                 send: send_fn
               )

      assert_received {:alert, title}
      assert title =~ "no plan"
      assert TradingPortfolio.TrackRecord.stored_plan(@monday) == nil
    end

    test "an alert that raises never fails the snapshot" do
      Application.put_env(:trading_portfolio, :alerts_enabled, true)
      on_exit(fn -> Application.put_env(:trading_portfolio, :alerts_enabled, false) end)

      assert {:ok, _run} =
               Schedule.pre_open(
                 now: ny(@monday, ~T[08:45:00]),
                 fetch_all: fn -> Fixtures.sources([]) end,
                 send: fn _, _, _, _ -> raise "notifier down" end
               )
    end

    test "confirm records one outcome per session, against the morning snapshot" do
      {:ok, run} =
        Schedule.pre_open(
          now: ny(@monday, ~T[08:45:00]),
          fetch_all: fn -> Fixtures.sources([]) end
        )

      waiting = fn -> {:error, "not evaluated"} end
      assert :waiting = Schedule.confirm(now: ny(@monday, ~T[09:31:00]), current_regime: waiting)
      assert RegimeChecks.for_date(@monday) == nil

      switched = fn -> current("stressed|down") end

      assert {:ok, check} =
               Schedule.confirm(now: ny(@monday, ~T[09:36:00]), current_regime: switched)

      assert %{status: "switched", morning_label: "normal|up", label: "stressed|down"} = check
      assert check.run_id == run.id

      assert {:skip, :already_decided} =
               Schedule.confirm(now: ny(@monday, ~T[09:40:00]), current_regime: switched)
    end

    test "a stored check can't be rewritten" do
      {:ok, check} =
        RegimeChecks.record(%{
          session_date: @monday,
          status: "unconfirmed",
          checked_at: ny(@monday, ~T[09:45:00])
        })

      assert_raise Postgrex.Error, ~r/append-only/, fn ->
        check |> Ecto.Changeset.change(status: "confirmed") |> Repo.update()
      end

      assert {:error, %Ecto.Changeset{}} =
               RegimeChecks.record(%{
                 session_date: @monday,
                 status: "confirmed",
                 checked_at: ny(@monday, ~T[09:50:00])
               })
    end
  end

  describe "intraday/1" do
    defp intraday(date, time),
      do: Schedule.intraday(now: ny(date, time), fetch_all: fn -> Fixtures.sources([]) end)

    test "snapshots from after the open to the close, and tells open pages" do
      Schedule.subscribe()
      assert {:ok, %{kind: "intraday"}} = intraday(@monday, ~T[09:45:00])
      assert_receive {:portfolio_updated, {:snapshot, _}}
      # cron starts a moment late: the run at the close still counts
      assert {:ok, _} = intraday(@monday, ~T[16:00:03])

      assert TradingPortfolio.TrackRecord.stored_plan(@monday) == nil
      assert Snapshots.latest_for_session(@monday, "pre_open") == nil
    end

    test "skips outside market hours, after an early close, and on holidays" do
      for t <- [~T[09:00:00], ~T[09:30:01], ~T[16:10:00]],
          do: assert({:skip, :outside_market_hours} = intraday(@monday, t))

      # Christmas Eve closes at 13:00.
      assert {:ok, _} = intraday(~D[2026-12-24], ~T[13:00:01])
      assert {:skip, :outside_market_hours} = intraday(~D[2026-12-24], ~T[13:10:00])
      assert {:skip, :not_a_trading_day} = intraday(~D[2026-12-25], ~T[11:00:00])
    end

    test "the cron entry runs the intraday worker every 15 minutes" do
      {_, cron} =
        Enum.find(
          Application.fetch_env!(:trading_portfolio, Oban)[:plugins],
          &match?({Oban.Plugins.Cron, _}, &1)
        )

      assert {"*/15 9-16 * * 1-5", TradingPortfolio.Workers.Intraday} in cron[:crontab]
    end
  end

  describe "next_snapshot/1" do
    test "follows the schedule, early closes, weekends and holidays" do
      next = fn d, t -> Schedule.next_snapshot(ny(d, t)) end
      eve = ~D[2026-12-24]

      assert next.(@monday, ~T[07:00:00]) == ny(@monday, ~T[08:45:00])
      assert next.(@monday, ~T[08:45:00]) == ny(@monday, ~T[09:45:00])
      assert next.(@monday, ~T[10:21:00]) == ny(@monday, ~T[10:30:00])
      assert next.(@monday, ~T[16:00:00]) == ny(@monday, ~T[16:15:00])
      assert next.(eve, ~T[13:00:00]) == ny(eve, ~T[16:15:00])
      # Christmas is a Friday: the next session is Monday.
      assert next.(eve, ~T[17:00:00]) == ny(~D[2026-12-28], ~T[08:45:00])
    end
  end

  describe "check now" do
    test "takes a snapshot any day and tells open pages" do
      Schedule.subscribe()
      fetch = fn -> Fixtures.sources([]) end

      assert {:ok, %{kind: "manual"}} =
               Schedule.check_now(now: ny(~D[2026-12-25], ~T[11:00:00]), fetch_all: fetch)

      assert_receive {:portfolio_updated, {:snapshot, _}}
    end

    test "queues one at a time, then none until the period has passed" do
      assert :started = Schedule.request_check()
      assert :running = Schedule.request_check()

      import Ecto.Query
      jobs = from(j in Oban.Job, where: j.worker == "TradingPortfolio.Workers.CheckNow")
      assert Repo.aggregate(jobs, :count) == 1

      Repo.update_all(jobs, set: [state: "completed", completed_at: DateTime.utc_now()])
      assert :too_soon = Schedule.request_check()

      old = DateTime.add(DateTime.utc_now(), -TradingPortfolio.Workers.CheckNow.period_s() - 1)
      Repo.update_all(jobs, set: [inserted_at: old, scheduled_at: old])
      assert :started = Schedule.request_check()
    end
  end

  test "previous_session_run is the latest run from an earlier New York date" do
    srcs = Fixtures.sources([])
    {:ok, fri} = Snapshots.record(srcs, "post_close", now: ny(~D[2026-12-18], ~T[16:15:00]))
    {:ok, _} = Snapshots.record(srcs, "pre_open", now: ny(@monday, ~T[08:45:00]))
    {:ok, mon} = Snapshots.record(srcs, "manual", now: ny(@monday, ~T[10:00:00]))

    assert Snapshots.previous_session_run(mon).id == fri.id
    assert Snapshots.latest_for_session(@monday, "pre_open").kind == "pre_open"
    assert Snapshots.latest_for_session(~D[2026-12-18], "pre_open") == nil
  end
end
