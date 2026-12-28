defmodule TradingPortfolioWeb.PortfolioLiveTest do
  use TradingPortfolioWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import TradingPortfolio.Fixtures

  alias TradingPortfolio.{RegimeChecks, Repo, Schedule, Snapshots}

  @id "01a1ec2a-9165-7784-8ceb-93ce20e641a2"
  @neg "01a147d5-b0fe-7fd1-bbd6-4f68687f1021"

  defp snapshot(srcs, opts \\ []) do
    {:ok, run} =
      Snapshots.record(srcs, Keyword.get(opts, :kind, "pre_open"),
        now: Keyword.get(opts, :now, DateTime.utc_now())
      )

    run
  end

  defp good_sources, do: sources([live_record(@id, 0.4), live_record(@neg, -0.4)])

  test "no snapshot yet says so and how to get one", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "No snapshot yet"
    assert html =~ "mix portfolio.snapshot"
  end

  test "the minute check picks up a new snapshot even without a broadcast", %{conn: conn} do
    snapshot(good_sources(), kind: "pre_open", now: DateTime.add(DateTime.utc_now(), -60))
    {:ok, view, html} = live(conn, ~p"/")
    assert html =~ "snapshot pre_open"

    snapshot(good_sources(), kind: "manual")
    send(view.pid, :tick)
    assert render(view) =~ "snapshot manual"
  end

  test "sections in the design order, full version_ids, labels, and no reserved words",
       %{conn: conn} do
    snapshot(good_sources())
    {:ok, _view, html} = live(conn, ~p"/")

    positions =
      for id <- ~w(source-health todays-plan capital-view alternatives changes track-record) do
        {pos, _} = :binary.match(html, ~s(id="#{id}"))
        pos
      end

    assert positions == Enum.sort(positions)
    assert html =~ @id
    assert html =~ @neg
    assert html =~ "simulated from past results"
    assert html =~ "Advisory · read-only"
    assert html =~ "consider pausing"
    assert html =~ "unproven" or html =~ "Unproven"
    refute html =~ ~r/\bedge\b/i
    # Nothing on the page sounds like a command to another app.
    refute html =~ ~r/>\s*(Activate|Pause|Promote|Resize)\s*</
  end

  test "click values never use phx-value-value, which a button's own value overwrites",
       %{conn: conn} do
    # In the browser, LiveView sends a <button>'s (empty) `value` as "value",
    # replacing phx-value-value; LiveViewTest doesn't, so check the markup.
    snapshot(good_sources())
    {:ok, _view, html} = live(conn, ~p"/")
    refute html =~ "phx-value-value"
    assert html =~ ~s(phx-value-choice="exploratory")
    assert html =~ ~s(phx-value-label="calm|up")
  end

  test "unexpected event params change nothing", %{conn: conn} do
    snapshot(good_sources())
    {:ok, view, _html} = live(conn, ~p"/")
    assert render_click(view, "levels", %{"value" => ""}) =~ "Strong only"
    assert render_click(view, "live_fills", %{}) =~ "All fills"
    assert render_click(view, "preset", %{"capital" => %{"x" => 1}}) =~ "Capital view"
    assert render_change(view, "limits", %{"limits" => %{"buckets" => "x"}}) =~ "Capital view"
  end

  test "returns are green when positive and red when negative", %{conn: conn} do
    snapshot(good_sources())
    {:ok, view, _html} = live(conn, ~p"/")

    pos = view |> element("#live-#{@id}") |> render()
    neg = view |> element("#live-#{@neg}") |> render()
    assert pos =~ ~r/class="font-data text-success">0\.400</
    assert neg =~ ~r/class="font-data text-error">-0\.400</
  end

  test "the regime mean pulled toward the overall mean is labelled blended", %{conn: conn} do
    snapshot(good_sources())
    {:ok, _view, html} = live(conn, ~p"/")

    assert html =~ "blended"
    refute html =~ "shrunk"
  end

  test "alternatives explain every tag they can show", %{conn: conn} do
    snapshot(good_sources())
    {:ok, view, _html} = live(conn, ~p"/")

    legend = view |> element("#alternatives #level-legend") |> render()
    for word <- ~w(strong leaning thin negative fragile exploratory), do: assert(legend =~ word)
    assert legend =~ "20+ closes, 10+ sessions"
  end

  test "running strategies show their regime fit and today's trades", %{conn: conn} do
    snapshot(good_sources())
    {:ok, view, _html} = live(conn, ~p"/")

    summary = view |> element("#running-summary") |> render()
    assert summary =~ "fit normal|up"
    assert view |> element("#today-paper") |> render() =~ "paper"
    assert view |> element("#today-live") |> render() =~ "live"
    row = view |> element("#live-#{@id}") |> render()
    assert row =~ "fits plan"
    assert row =~ "for normal|up"
  end

  describe "plan P&L" do
    @off "01a147d5-b0fe-7fd1-bbd6-4f68687f1022"

    # Evidence runs 2026-10-01..12, so 2026-10-13 is a new session.
    defp today_close(rec, r, attrs \\ %{}) do
      close =
        struct!(
          hd(rec.closes),
          Map.merge(
            %{
              session_date: ~D[2026-10-13],
              entered_at: ~U[2026-10-13 14:00:00Z],
              exited_at: ~U[2026-10-13 14:30:00Z],
              r: r,
              pnl_net: r * 10.0
            },
            attrs
          )
        )

      %{rec | closes: rec.closes ++ [close]}
    end

    test "keeps the morning's members when one turns bad and another is switched off",
         %{conn: conn} do
      a = live_record(@id, 0.1)
      b = live_record(@neg, 0.4)
      off = live_record(@off, 0.4, "stressed|down")
      snapshot(sources([a, b, off]), now: ~U[2026-10-13 12:45:00Z])

      {:ok, view, _html} = live(conn, ~p"/")
      assert view |> element("#plan-pnl") |> render() =~ "no trades yet"
      refute has_element?(view, "#plan-pnl-live")

      # a loses enough to stop fitting, b loses and is deactivated, the
      # off-regime one makes money that isn't the plan's.
      a = a |> today_close(-30.0) |> today_close(0.7, %{simulated?: true})
      b = %{today_close(b, -2.0) | live?: false, active: false}
      off = today_close(off, 9.0)
      snapshot(sources([a, b, off]), kind: "post_close", now: ~U[2026-10-13 20:15:00Z])
      send(view.pid, :tick)

      refute view |> element("#live-#{@id}") |> render() =~ "fits plan"
      live = view |> element("#plan-pnl-live") |> render()
      assert live =~ "-$320.00"
      assert live =~ "2 closed"
      paper = view |> element("#plan-pnl-paper") |> render()
      assert paper =~ "$7.00"
      assert paper =~ "1 closed"

      # The fills toggle doesn't change who is in the plan.
      render_click(view, "live_fills", %{"choice" => "real"})
      assert view |> element("#plan-pnl-live") |> render() =~ "-$320.00"

      # An alternative counts its own strategies.
      render_click(view, "view_regime", %{"label" => "stressed|down"})
      assert view |> element("#plan-pnl-live") |> render() =~ "$90.00"
      render_click(view, "view_regime", %{"label" => "calm|up"})
      assert view |> element("#plan-pnl") |> render() =~ "no running strategy fit the plan"
    end

    test "during the session the suggestion and capital set stay on the morning's evidence",
         %{conn: conn} do
      a = live_record(@id, 0.1)
      snapshot(sources([a]), now: ~U[2026-10-13 12:45:00Z])
      {:ok, view, _html} = live(conn, ~p"/")
      assert view |> element("#live-#{@id}") |> render() =~ "fits plan"
      capital = view |> element("#capital-view") |> render()

      bad = sources([today_close(a, -30.0)])
      snapshot(bad, kind: "intraday", now: ~U[2026-10-13 14:10:00Z])
      send(view.pid, :tick)
      row = view |> element("#live-#{@id}") |> render()
      assert row =~ "fits plan"
      refute row =~ "consider pausing"
      assert view |> element("#capital-view") |> render() == capital
      assert view |> element("#plan-pnl-live") |> render() =~ "-$300.00"

      # One failed read says so and shows no figure.
      down = Map.put(bad, :trading_live, {:error, "connection refused"})
      snapshot(down, kind: "intraday", now: ~U[2026-10-13 14:20:00Z])
      send(view.pid, :tick)
      assert view |> element("#plan-pnl") |> render() =~ "unknown: trading_live is down"

      # After the close the day's trades count as evidence.
      snapshot(bad, kind: "post_close", now: ~U[2026-10-13 20:15:00Z])
      send(view.pid, :tick)
      refute view |> element("#live-#{@id}") |> render() =~ "fits plan"
    end

    test "without a snapshot from before the open it is unknown, not a guess", %{conn: conn} do
      rec = today_close(live_record(@id, 0.4), 1.0)
      snapshot(sources([rec]), kind: "manual", now: ~U[2026-10-13 18:00:00Z])
      {:ok, view, _html} = live(conn, ~p"/")

      assert view |> element("#plan-pnl") |> render() =~
               "unknown: no snapshot from before the open"
    end
  end

  test "source health says what each ok source supplied, and DOWN in words", %{conn: conn} do
    snapshot(good_sources() |> Map.put(:trading_pairs, {:error, "connection refused"}))
    {:ok, view, _html} = live(conn, ~p"/")

    fact = fn app -> view |> element("#health-#{app}") |> render() end
    assert fact.(:trading_system) =~ ~r/text-warning.*0 on paper/s
    refute fact.(:trading_live) =~ "text-warning"
    assert fact.(:trading_live) =~ "2 running"
    assert fact.(:trading_signal) =~ "normal|up"
    assert fact.(:trading_risk) =~ "$12,000"

    refute has_element?(view, "#health-trading_pairs")
    assert view |> element("#source-health") |> render() =~ ~r/trading_pairs.*?>\s*down\s*</s
  end

  test "a zero or missing return is muted; DIVERGING forces red" do
    alias TradingPortfolioWeb.PortfolioComponents, as: PC
    assert render_component(&PC.signed/1, value: nil) =~ "text-base-content/50"
    assert render_component(&PC.signed/1, value: 0.0) =~ "text-base-content/50"
    assert render_component(&PC.signed/1, value: 0.2, force: "error") =~ "text-error"
    assert render_component(&PC.signed/1, value: -8.12, format: :usd2) =~ "-$8.12"
  end

  test "every version_id has a copy button that only copies", %{conn: conn} do
    snapshot(good_sources())
    {:ok, view, html} = live(conn, ~p"/")

    for id <- [@id, @neg] do
      assert view |> element("#live-#{id} button[data-copy='#{id}']") |> has_element?()
    end

    assert html =~ "hero-document-duplicate"
    # Client-side only: no server event, and the id is never put in script.
    refute html =~ ~r/data-copy="[^"]*"[^>]*phx-click/
    refute html =~ "onclick"
    refute html =~ "navigator.clipboard"
  end

  test "Check now queues one check and shows the result when it arrives", %{conn: conn} do
    snapshot(good_sources() |> Map.put(:trading_risk, {:error, "connection refused"}))
    {:ok, view, html} = live(conn, ~p"/")
    assert html =~ ~r/next (\w+ \d+ \w+ )?\d\d:\d\d ET/

    view |> element("#check-now") |> render_click()
    assert has_element?(view, "#check-now[disabled]", "Checking…")
    # Another page's click joins the same check.
    {:ok, other, _html} = live(conn, ~p"/")
    other |> element("#check-now") |> render_click()
    assert Repo.aggregate(Oban.Job, :count) == 1

    # An update that isn't a snapshot doesn't end it.
    Schedule.broadcast({:regime_check, "confirmed"})
    assert has_element?(view, "#check-now[disabled]")

    Schedule.check_now(fetch_all: &good_sources/0)
    assert has_element?(view, "#check-now:not([disabled])", "Check now")
    refute view |> element("#source-health") |> render() =~ "was down at"

    Repo.update_all(Oban.Job, set: [state: "completed"])
    view |> element("#check-now") |> render_click()
    assert view |> element("#check-note") |> render() =~ "less than 2 minutes ago"
    refute has_element?(view, "#check-now[disabled]")
  end

  test "a down source is named at the top with what is missing", %{conn: conn} do
    snapshot(good_sources() |> Map.put(:trading_risk, {:error, "connection refused"}))
    {:ok, view, _html} = live(conn, ~p"/")

    strip = view |> element("#source-health") |> render()
    assert strip =~ ~r/trading_risk<\/span>\s*was down at \d\d:\d\d ET/
    assert strip =~ "net liquidation: Now uses the setting"
    assert strip =~ "connection refused"
  end

  test "trading_live down: live is unknown, not empty, and there is no capital view",
       %{conn: conn} do
    snapshot(good_sources() |> Map.put(:trading_live, {:error, "timeout"}))
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "Live now: unknown"
    assert html =~ "trading_live is down"
  end

  test "an old snapshot is flagged as stale", %{conn: conn} do
    snapshot(good_sources(), now: DateTime.add(DateTime.utc_now(), -3, :day))
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#stale-strip")
  end

  test "controls recalculate the page and say they are not saved", %{conn: conn} do
    srcs = good_sources()
    snapshot(srcs)
    {:ok, view, html} = live(conn, ~p"/")
    assert html =~ "not saved"

    assert view |> element("#live-fills-toggle button", "Real fills") |> render_click() =~
             "real fills"

    html = view |> element("#presets button", "$25,000") |> render_click()
    assert html =~ "Compare"
    assert html =~ "$25,000"

    html = view |> form("#capital-form", %{"now" => "50000"}) |> render_change()
    assert html =~ "what-if"
    assert html =~ "$50,000"

    # The stored snapshot is unchanged.
    assert Snapshots.sources(Snapshots.latest()) == srcs
  end

  test "a what-if risk-per-trade edit changes the size and is marked", %{conn: conn} do
    snapshot(good_sources())
    {:ok, view, _html} = live(conn, ~p"/")

    size = fn html ->
      [_, n] = Regex.run(~r/size <span class="text-base-content">(\d+)<\/span>/, html)
      String.to_integer(n)
    end

    before = view |> element("#capital-table") |> render() |> size.()

    html =
      view |> form("#limits-form", %{"limits" => %{"risk_per_trade" => "0.6"}}) |> render_change()

    assert html =~ "what-if edits applied"
    assert view |> element("#capital-table") |> render() |> size.() > before
  end

  test "a switched label after the open makes its alternative the plan", %{conn: conn} do
    run = snapshot(good_sources())

    {:ok, _} =
      RegimeChecks.record(%{
        session_date: Schedule.session_date(DateTime.utc_now()),
        status: "switched",
        morning_label: "normal|up",
        label: "stressed|down",
        checked_at: DateTime.utc_now(),
        run_id: run.id
      })

    {:ok, view, _html} = live(conn, ~p"/")
    plan = view |> element("#todays-plan") |> render()
    assert plan =~ "stressed|down"
    assert plan =~ "switched after the open"
    assert plan =~ "Today&#39;s plan (switched)"
    assert view |> element("#plan-status") |> render() =~ "was normal|up"
    assert view |> element("#alternatives-today") |> render() =~ "switched after the open"
  end

  test "any alternative can be viewed, clearly marked, and switched back", %{conn: conn} do
    snapshot(good_sources())
    {:ok, view, _html} = live(conn, ~p"/")

    html = view |> element("#alt-calm\\|up button", "view plan") |> render_click()
    assert html =~ "Viewing the alternative for calm|up"
    assert view |> element("#todays-plan > header") |> render() =~ "Alternative plan: calm|up"
    assert view |> element("#plan-frame-label") |> render() =~ "Alternative plan: calm|up"
    assert has_element?(view, "#plan-frame[data-plan=alternative]")

    html = view |> element("#viewing-alternative button") |> render_click()
    refute html =~ "Viewing the alternative"
    assert view |> element("#plan-frame-label") |> render() =~ "Today&#39;s plan:"
    assert has_element?(view, "#plan-frame[data-plan=today]")
  end

  test "changes since yesterday compare with the previous session's snapshot", %{conn: conn} do
    snapshot(sources([live_record(@id, 0.4), live_record(@neg, 0.4)]),
      kind: "post_close",
      now: DateTime.add(DateTime.utc_now(), -1, :day)
    )

    snapshot(good_sources())
    {:ok, view, _html} = live(conn, ~p"/")
    changes = view |> element("#changes") |> render()
    assert changes =~ @neg
    assert changes =~ "consider pausing"
  end

  test "a new snapshot reloads the page", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/")
    assert html =~ "No snapshot yet"

    run = snapshot(good_sources())
    Schedule.broadcast({:snapshot, run.id})
    assert render(view) =~ @id
  end

  describe "track record panel" do
    test "with nothing measured, it is unproven and says when measuring starts", %{conn: conn} do
      snapshot(good_sources())
      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ ~s(id="track-empty")
      assert html =~ "0 of 20 sessions"
      refute html =~ ~s(id="track-totals")
    end

    test "today's stored plan shows a provisional row; stored results show totals",
         %{conn: conn} do
      alias TradingPortfolio.TrackRecord
      alias TradingPortfolio.TrackRecord.SessionResult

      # Plans are stored only from a snapshot taken before the open.
      today = Schedule.session_date(DateTime.utc_now())
      now = DateTime.new!(today, ~T[08:45:00], "America/New_York")
      run = snapshot(good_sources(), now: now)
      {:ok, sp} = TrackRecord.store_plan(run, Snapshots.sources(run), now: now)

      past = Date.add(sp.session_date, -1)

      Repo.insert!(%SessionResult{
        session_date: past,
        stored_plan_id: sp.id,
        run_id: run.id,
        counted: true,
        risk_unit: 36.0,
        plan_usd: 12.5,
        actual_usd: -4.0,
        equal_usd: 3.0,
        trades: %{"session" => 4},
        strategies: [%{"version_id" => @id, "r_sum" => 0.5}],
        notes: [],
        evaluated_at: Snapshots.stored_time(now)
      })

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ ~s(id="track-provisional")
      assert html =~ ~s(id="track-#{past}")
      assert html =~ "1 of 20 sessions"
      assert html =~ ~r/id="track-total-plan".*?text-success[^>]*>\+?\$12\.50/s
      assert html =~ ~r/id="track-total-actual".*?text-error[^>]*>-\$4\.00/s
      refute html =~ ~r/\bedge\b/i

      # Every variant is on the board; @id's 0.5 R at $36 is $18 for any set holding it.
      board = view_board(html)
      assert board =~ "Plan variants"
      assert board =~ ~s(id="variant-skip_off_regime")
      assert board =~ ~r/id="variant-all_running".*?\$18\.00/s
      assert board =~ "leading"
    end
  end

  defp view_board(html) do
    [_, rest] = String.split(html, ~s(id="track-variants"), parts: 2)
    rest
  end
end
