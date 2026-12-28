defmodule TradingPortfolioWeb.PortfolioLive do
  @moduledoc """
  The plan page. Order (DESIGN.md): source health, today's plan, capital
  view, alternatives by regime, changes since yesterday, track record.

  Everything is computed from stored snapshots with the pure `Plan` and
  `Capital` modules; nothing here fetches from or writes to another app.
  "Check now" only queues a snapshot (`Schedule.request_check/0`).
  The controls (live fills, evidence level, capital, limit what-ifs, which
  regime to view) recalculate this page only and are never saved.
  """
  use TradingPortfolioWeb, :live_view

  import TradingPortfolioWeb.PortfolioComponents
  import TradingPortfolioWeb.PortfolioLive.{LimitsForm, View}

  alias TradingPortfolio.{
    Capital,
    Plan,
    PlanDiff,
    RegimeChecks,
    Schedule,
    Snapshots,
    TrackRecord
  }

  alias TradingPortfolio.Snapshots.Cache
  alias TradingPortfolioWeb.PortfolioLive.{CapitalPanel, PlanPanels, TrackRecordPanel}

  @reload_every_ms 60_000
  # Longer than the fetcher's 60 s limit per source.
  @check_gives_up_s 90

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Schedule.subscribe()
      :timer.send_interval(@reload_every_ms, :tick)
    end

    {:ok,
     socket
     |> assign(
       page_title: "Plan",
       live_fills: :all,
       levels: :strong,
       view_regime: nil,
       now_override: nil,
       compare_capital: Capital.target_capital(),
       limit_form: %{},
       limit_overrides: nil,
       checking: nil,
       check_note: nil
     )
     |> load()}
  end

  @impl true
  def handle_info({:portfolio_updated, _what}, socket), do: {:noreply, load(socket)}

  # Check every minute so an open page notices a missed run, a new day, or
  # a regime check, even if no broadcast arrives. Only small queries run
  # here; everything is rebuilt only when one of them changed.
  def handle_info(:tick, socket), do: {:noreply, socket |> refresh() |> give_up_check()}

  @impl true
  def handle_event("check_now", _params, socket) do
    {checking, note} =
      case Schedule.request_check() do
        :too_soon -> {nil, "checked less than 2 minutes ago"}
        _started_or_running -> {DateTime.utc_now(), nil}
      end

    {:noreply, assign(socket, checking: checking, check_note: note)}
  end

  def handle_event("live_fills", %{"choice" => v}, socket) when v in ~w(all real),
    do:
      {:noreply,
       socket |> assign(live_fills: String.to_existing_atom(v)) |> build_plans() |> recompute()}

  def handle_event("levels", %{"choice" => v}, socket) when v in ~w(strong exploratory),
    do: {:noreply, socket |> assign(levels: String.to_existing_atom(v)) |> recompute()}

  def handle_event("view_regime", params, socket) do
    view = if params["label"] in Plan.labels(), do: params["label"]
    {:noreply, socket |> assign(view_regime: view) |> recompute()}
  end

  def handle_event("capital", params, socket) do
    socket =
      socket
      |> maybe_assign(:now_override, positive(params["now"]))
      |> maybe_assign(:compare_capital, positive(params["compare"]))

    {:noreply, recompute(socket)}
  end

  def handle_event("preset", %{"capital" => c}, socket) when is_binary(c) do
    case positive(c) do
      nil -> {:noreply, socket}
      v -> {:noreply, socket |> assign(compare_capital: v) |> recompute()}
    end
  end

  def handle_event("reset_capital", _, socket) do
    {:noreply,
     socket
     |> assign(now_override: nil, compare_capital: Capital.target_capital())
     |> recompute()}
  end

  def handle_event("limits", %{"limits" => form}, socket) when is_map(form) do
    {:noreply,
     socket
     |> assign(limit_form: clean_limit_form(form), limit_overrides: parse_limits(form))
     |> recompute()}
  end

  def handle_event("reset_limits", _, socket) do
    {:noreply, socket |> assign(limit_form: %{}, limit_overrides: nil) |> recompute()}
  end

  # Anything else (an unknown value, an odd shape) changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # --- loading --------------------------------------------------------

  # What the page is built from, by cheap queries only (no blobs).
  defp inputs do
    now = DateTime.utc_now()
    today = Schedule.session_date(now)
    run = Snapshots.latest()
    prev = run && Snapshots.previous_session_run(run)
    check = RegimeChecks.for_date(today)
    %{now: now, today: today, run: run, prev: prev, check: check}
  end

  defp key(%{run: run, prev: prev, today: today, check: check}),
    do: {run && run.id, prev && prev.id, today, check}

  defp refresh(socket) do
    i = inputs()

    if key(i) == socket.assigns.load_key do
      a = socket.assigns
      assign(socket, now: i.now, stale: a.run && stale(a.run, i.now, i.today))
    else
      load(socket, i)
    end
  end

  # A new snapshot answers a pending check.
  defp settle_check(socket, run) do
    old = socket.assigns[:run]

    if run && old && run.id == old.id,
      do: socket,
      else: assign(socket, checking: nil, check_note: nil)
  end

  defp give_up_check(%{assigns: %{checking: %DateTime{} = since}} = socket) do
    if DateTime.diff(DateTime.utc_now(), since) > @check_gives_up_s,
      do: assign(socket, checking: nil, check_note: "the check did not finish"),
      else: socket
  end

  defp give_up_check(socket), do: socket

  defp load(socket, i \\ inputs()) do
    sources = i.run && Snapshots.plan_sources(i.run, &Cache.sources/1)

    socket
    |> settle_check(i.run)
    |> assign(
      load_key: key(i),
      now: i.now,
      today: i.today,
      run: i.run,
      sources: sources,
      health: Plan.health(sources || %{}),
      prev_run: i.prev,
      morning_run: i.run && Snapshots.morning_run(i.run),
      check: i.check,
      track: TrackRecord.record(today: i.today, run: i.run, sources: sources)
    )
    |> build_plans()
    |> recompute()
  end

  # The plan's dollars for the snapshot's session. Members are judged on all
  # fills, like the stored plan, so the fills toggle never moves this figure.
  defp plan_pnl(nil, _label, _a), do: nil

  defp plan_pnl(plan, label, a) do
    if Snapshots.before_open?(a.run) do
      :before_open
    else
      a.morning_run
      |> then(&(&1 && Plan.build(Cache.sources(&1), label, live_fills: :all, now: &1.taken_at)))
      |> Plan.session_pnl(plan)
    end
  end

  # Plans depend only on the snapshot and the live-fills choice, never on
  # capital or limits: build every label's once here, not on each event.
  defp build_plans(%{assigns: %{run: nil}} = socket),
    do: assign(socket, plans: %{}, prev_plans: %{})

  defp build_plans(socket) do
    a = socket.assigns
    plans = Plan.alternatives(a.sources, live_fills: a.live_fills, now: a.run.taken_at)

    prev_plans =
      if a.prev_run,
        do:
          Plan.alternatives(Cache.sources(a.prev_run),
            live_fills: a.live_fills,
            now: a.prev_run.taken_at
          ),
        else: %{}

    assign(socket, plans: plans, prev_plans: prev_plans)
  end

  defp recompute(%{assigns: %{run: nil}} = socket),
    do: assign(socket, plan: nil, plan_pnl: nil, stale: nil, label_status: nil)

  defp recompute(socket) do
    a = socket.assigns
    src = a.sources
    {primary, label_status} = primary_label(a.run, a.check)
    label = a.view_regime || primary
    plan = label && plan_for(a.plans, label, a)

    now_info = Capital.now_capital(src)
    now_capital = a.now_override || now_info.value
    cap_opts = [levels: a.levels, limits: a.limit_overrides]

    {cap_now, cap_cmp, presets} =
      if plan do
        {Capital.build(src, plan, now_capital, cap_opts),
         Capital.build(src, plan, a.compare_capital, cap_opts),
         Capital.preset_table(src, plan, cap_opts)}
      else
        {nil, nil, nil}
      end

    alternatives =
      for l <- Plan.labels(), l != label do
        alt = plan_for(a.plans, l, a)

        fits =
          case Capital.build(src, alt, now_capital, cap_opts) do
            {:ok, v} -> length(v.chosen)
            _ -> nil
          end

        %{label: l, plan: alt, fits_now: fits, primary?: l == primary}
      end

    prev_plan = label && a.prev_run && plan_for(a.prev_plans, label, a, a.prev_run)

    {now_view, cmp_view, cap_error} =
      case {cap_now, cap_cmp} do
        {{:ok, n}, {:ok, c}} -> {n, c, nil}
        {{:error, e}, _} -> {nil, nil, e}
        _ -> {nil, nil, nil}
      end

    assign(socket,
      primary: primary,
      label: label,
      label_status: label_status,
      label_kind: elem(label_status, 0),
      now_view: now_view,
      cmp_view: cmp_view,
      cap_error: cap_error,
      cap_rows: capital_rows(cap_now, cap_cmp),
      preset_rows:
        case presets do
          {:ok, rows} -> rows
          _ -> []
        end,
      plan: plan,
      plan_pnl: plan_pnl(plan, label, a),
      stale: stale(a.run, a.now, a.today),
      now_info: now_info,
      now_capital: now_capital,
      cap_now: cap_now,
      cap_cmp: cap_cmp,
      presets: presets,
      compare: compare(cap_now, cap_cmp),
      base_limits: base_limits(src),
      alternatives: alternatives,
      diff: plan && PlanDiff.diff(prev_plan, plan)
    )
  end

  # A label outside Plan.labels/0 (an unexpected one from trading_signal)
  # isn't prebuilt.
  defp plan_for(plans, label, a, run \\ nil) do
    run = run || a.run

    Map.get_lazy(plans, label, fn ->
      Plan.build(Snapshots.plan_sources(run, &Cache.sources/1), label,
        live_fills: a.live_fills,
        now: run.taken_at
      )
    end)
  end

  defp maybe_assign(socket, _key, nil), do: socket
  defp maybe_assign(socket, key, v), do: assign(socket, key, v)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="space-y-6">
        <%= if is_nil(@run) do %>
          <.panel id="source-health" title="Source health" icon="hero-signal">
            <:aside><PlanPanels.check_now checking={@checking} note={@check_note} /></:aside>
            <.answer heading="No snapshot yet" icon="hero-camera">
              The 08:45 job takes one on trading days, or run <span class="text-primary">mix portfolio.snapshot</span>.
            </.answer>
          </.panel>
        <% else %>
          <PlanPanels.source_health
            check={@check}
            check_note={@check_note}
            checking={@checking}
            now={@now}
            health={@health}
            now_info={@now_info}
            plan={@plan}
            run={@run}
            sources={@sources}
            stale={@stale}
          />

          <PlanPanels.todays_plan
            check={@check}
            label={@label}
            label_kind={@label_kind}
            label_status={@label_status}
            live_fills={@live_fills}
            plan={@plan}
            plan_pnl={@plan_pnl}
            primary={@primary}
            view_regime={@view_regime}
          />

          <CapitalPanel.capital_view
            base_limits={@base_limits}
            cap_error={@cap_error}
            cap_rows={@cap_rows}
            cmp_view={@cmp_view}
            compare={@compare}
            compare_capital={@compare_capital}
            levels={@levels}
            limit_form={@limit_form}
            limit_overrides={@limit_overrides}
            now_capital={@now_capital}
            now_info={@now_info}
            now_override={@now_override}
            now_view={@now_view}
            plan={@plan}
            preset_rows={@preset_rows}
          />

          <PlanPanels.alternatives alternatives={@alternatives} check={@check} />

          <PlanPanels.changes diff={@diff} label={@label} prev_run={@prev_run} />

          <TrackRecordPanel.track_record_panel track={@track} />
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
