defmodule TradingPortfolioWeb.PortfolioLive do
  @moduledoc """
  The plan page. Order (DESIGN.md): source health, today's plan, capital
  view, alternatives by regime, changes since yesterday, track record.

  Everything is computed from stored snapshots with the pure `Plan` and
  `Capital` modules; nothing here fetches from or writes to another app.
  The controls (live fills, evidence level, capital, limit what-ifs, which
  regime to view) recalculate this page only and are never saved.
  """
  use TradingPortfolioWeb, :live_view

  import TradingPortfolioWeb.PortfolioComponents

  alias TradingPortfolio.{Capital, Plan, PlanDiff, RegimeChecks, Schedule, Snapshots, TrackRecord}
  alias TradingPortfolio.Snapshots.Cache

  # What a down source takes away, for the strip at the top.
  @missing %{
    trading_system: "its paper versions are not screened",
    trading_options_sim: "its paper versions are not screened",
    trading_pairs: "its paper versions are not screened",
    trading_live: "what is live now, its limits, and the whole capital view",
    trading_signal: "today's regime label: pick a label under Alternatives",
    trading_risk: "net liquidation: Now uses the setting"
  }
  @snapshot_stale_hours 24
  @morning_run_by ~T[08:50:00]
  @reload_every_ms 60_000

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
       limit_overrides: nil
     )
     |> load()}
  end

  @impl true
  def handle_info({:portfolio_updated, _what}, socket), do: {:noreply, load(socket)}

  # Check every minute so an open page notices a missed run, a new day, or
  # a regime check, even if no broadcast arrives. Only small queries run
  # here; everything is rebuilt only when one of them changed.
  def handle_info(:tick, socket), do: {:noreply, refresh(socket)}

  @impl true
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

  defp load(socket, i \\ inputs()) do
    sources = i.run && Cache.sources(i.run)

    socket
    |> assign(
      load_key: key(i),
      now: i.now,
      today: i.today,
      run: i.run,
      sources: sources,
      health: Plan.health(sources || %{}),
      prev_run: i.prev,
      check: i.check,
      track: TrackRecord.record(today: i.today, run: i.run, sources: sources)
    )
    |> build_plans()
    |> recompute()
  end

  # Plans depend only on the snapshot and the live-fills choice, never on
  # capital or limits: build every label's once here, not on each event.
  defp build_plans(%{assigns: %{run: nil}} = socket),
    do: assign(socket, plans: %{}, prev_plans: %{})

  defp build_plans(socket) do
    a = socket.assigns
    opts = [live_fills: a.live_fills, now: a.run.taken_at]
    plans = Map.new(Plan.labels(), &{&1, Plan.build(a.sources, &1, opts)})

    prev_plans =
      if a.prev_run do
        prev_sources = Cache.sources(a.prev_run)
        prev_opts = [live_fills: a.live_fills, now: a.prev_run.taken_at]
        Map.new(Plan.labels(), &{&1, Plan.build(prev_sources, &1, prev_opts)})
      else
        %{}
      end

    assign(socket, plans: plans, prev_plans: prev_plans)
  end

  defp recompute(%{assigns: %{run: nil}} = socket),
    do: assign(socket, plan: nil, stale: nil, label_status: nil)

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
      Plan.build(Cache.sources(run), label, live_fills: a.live_fills, now: run.taken_at)
    end)
  end

  defp primary_label(run, check) do
    case check do
      %{status: "confirmed", label: l} ->
        {l, {:info, "confirmed after the open#{evaluated(check)}"}}

      %{status: "switched", label: l} ->
        {l,
         {:warning,
          "switched after the open: the 08:45 plan was for #{check.morning_label || "no label"}; " <>
            "trading_signal evaluated #{l}#{evaluated(check)}, so its alternative is now the plan"}}

      %{status: "unconfirmed"} ->
        {check.morning_label || run.regime_label,
         {:warning,
          "unconfirmed: trading_signal had not evaluated today's label by 09:45. " <>
            "Read the alternatives as well"}}

      nil ->
        {run.regime_label,
         {:info, "last known label from the #{run.kind} snapshot; confirmed after the open"}}
    end
  end

  defp evaluated(%{evaluated_at: %DateTime{} = t}), do: " (evaluated #{ny_time(t)})"
  defp evaluated(_), do: ""

  defp stale(run, now, today) do
    hours = DateTime.diff(now, run.taken_at, :hour)
    run_date = Schedule.session_date(run.taken_at)
    ny_now = now |> Schedule.ny() |> DateTime.to_time()

    cond do
      Schedule.trading_day?(today) and run_date != today and
          Time.compare(ny_now, @morning_run_by) != :lt ->
        "no snapshot yet today: the 08:45 run has not happened (is the server running?). " <>
          "Everything below is from #{ny_time(run.taken_at)}"

      hours >= @snapshot_stale_hours ->
        "the latest snapshot is #{hours} hours old (#{ny_time(run.taken_at)}): " <>
          "everything below is from then"

      true ->
        nil
    end
  end

  defp compare({:ok, a}, {:ok, b}), do: Capital.compare(a, b)
  defp compare(_, _), do: nil

  defp base_limits(src) do
    case Capital.limits(src) do
      {:ok, l} -> l
      _ -> nil
    end
  end

  # --- form parsing ---------------------------------------------------

  defp positive(s) when not is_binary(s), do: nil

  defp positive(s) when is_binary(s) do
    case Float.parse(String.replace(s, ~r/[,$\s]/, "")) do
      {v, _} when v > 0 -> v
      _ -> nil
    end
  end

  defp maybe_assign(socket, _key, nil), do: socket
  defp maybe_assign(socket, key, v), do: assign(socket, key, v)

  # Keep only string values in the shape the form renders, so an odd
  # payload can't break the page on the next render.
  defp clean_limit_form(form) do
    top =
      for k <- ~w(risk_per_trade max_open_risk max_gross_notional),
          is_binary(form[k]),
          into: %{},
          do: {k, form[k]}

    buckets =
      for {name, b} <- (is_map(form["buckets"]) && form["buckets"]) || %{},
          is_binary(name) and is_map(b),
          into: %{} do
        {name,
         for(k <- ~w(max_open_risk max_gross_notional), is_binary(b[k]), into: %{}, do: {k, b[k]})}
      end

    Map.put(top, "buckets", buckets)
  end

  # Percent strings -> fractions; blank keeps trading_live's value.
  defp parse_limits(form) do
    p = fn s -> with v when is_number(v) <- positive(s), do: v / 100.0 end

    %{
      risk_per_trade: p.(form["risk_per_trade"]),
      max_open_risk: p.(form["max_open_risk"]),
      max_gross_notional: p.(form["max_gross_notional"]),
      buckets:
        for {name, b} <- (is_map(form["buckets"]) && form["buckets"]) || %{},
            is_map(b),
            into: %{} do
          {name,
           %{
             max_open_risk: p.(b["max_open_risk"]),
             max_gross_notional: p.(b["max_gross_notional"])
           }}
        end
    }
  end

  # --- view helpers ---------------------------------------------------

  defp missing(app), do: Map.get(@missing, app, "its data")

  # What an "ok" source supplied to the snapshot, in a few words. Real
  # data in the tile shows the source is up without relying on colour.
  defp health_fact(app, {:ok, %{records: recs}}, _now)
       when app in [:trading_system, :trading_options_sim, :trading_pairs],
       do: "#{length(recs)} on paper"

  defp health_fact(:trading_live, {:ok, %{records: recs}}, _now),
    do: "#{Enum.count(recs, & &1[:live?])} running"

  defp health_fact(:trading_signal, {:ok, %{label: label} = r}, _now) when is_binary(label),
    do: if(r[:source] == :last_session, do: "#{label} (last session)", else: label)

  defp health_fact(
         :trading_risk,
         {:ok, %{value: v, currency: cur}},
         %{source: :trading_risk} = now
       )
       when is_number(v),
       do: if(cur in ["USD", nil], do: usd(v), else: "#{usd(now.value)} (#{cur})")

  defp health_fact(:trading_risk, {:ok, %{value: v, currency: cur}}, _now) when is_number(v),
    do: "#{round(v)} #{cur}"

  defp health_fact(_app, _source, _now), do: "ok"

  # Up, but nothing in it: worth a look (amber), not an error.
  defp supplied_nothing?({:ok, %{records: []}}), do: true
  defp supplied_nothing?(_), do: false

  defp edited?(nil), do: false

  defp edited?(o),
    do:
      Enum.any?([o.risk_per_trade, o.max_open_risk, o.max_gross_notional], &is_number/1) or
        Enum.any?(o.buckets, fn {_, b} -> Enum.any?(Map.values(b), &is_number/1) end)

  # Strategy rows for the side-by-side Now / compare table, in one order.
  defp capital_rows({:ok, now}, {:ok, cmp}) do
    ids = fn v -> Enum.map(v.chosen, fn {p, _, _} -> p.version_id end) end
    order = Enum.uniq(ids.(cmp) ++ ids.(now))
    profiles = Map.new(now.chosen ++ cmp.chosen, fn {p, _, _} -> {p.version_id, p} end)
    Enum.map(order, &%{profile: profiles[&1], now: cell(now, &1), cmp: cell(cmp, &1)})
  end

  defp capital_rows(_, _), do: []

  defp cell(view, id) do
    case Enum.find(view.chosen, fn {p, _, _} -> p.version_id == id end) do
      {_, s, e} ->
        {:in, s, e}

      nil ->
        case Enum.find(view.no_fit, &(&1.profile.version_id == id)) do
          %{min_capital: c, limit: l} ->
            {:out, "fits from #{usd(c)} (#{limit_text(l)})"}

          nil ->
            case Enum.find(view.skipped, &(&1.profile.version_id == id)) do
              %{reason: r} -> {:out, r}
              nil -> {:out, "not in the set"}
            end
        end
    end
  end

  defp limit_text({:bucket_open_risk, b}), do: "#{b} bucket open risk"
  defp limit_text({:bucket_gross_notional, b}), do: "#{b} bucket notional"
  defp limit_text(name), do: name |> to_string() |> String.replace("_", " ")

  defp count(rows, action), do: Enum.count(rows || [], &(&1.action == action))

  defp running(plan), do: Enum.filter(plan.live || [], & &1.record.live?)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="space-y-6">
        <%= if is_nil(@run) do %>
          <.panel id="source-health" title="Source health" icon="hero-signal">
            <.answer heading="No snapshot yet" icon="hero-camera">
              The 08:45 job takes one on trading days, or run <span class="text-primary">mix portfolio.snapshot</span>.
            </.answer>
          </.panel>
        <% else %>
          <%!-- 1. Source health --%>
          <.panel id="source-health" title="Source health" icon="hero-signal">
            <:aside>
              <span class="font-data text-[11px] text-base-content/60">
                snapshot {@run.kind} · {ny_time(@run.taken_at)}
              </span>
            </:aside>
            <.strip :if={@stale} kind={:error} id="stale-strip">{@stale}</.strip>
            <.strip
              :for={h <- (@plan && @plan.health) || @health}
              :if={h.status != :ok}
              kind={:error}
            >
              <span class="uppercase">{h.app} down</span>
              — missing {missing(h.app)}. <span class="text-error/70">{h.error}</span>
            </.strip>
            <.strip :for={w <- (@plan && @plan.warnings) || []} kind={:warning}>{w}</.strip>
            <.strip :for={w <- @now_info.warnings} kind={:warning}>{w}</.strip>
            <div class="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-6 gap-px bg-base-300 border border-base-300">
              <div
                :for={h <- @health}
                class="bg-base-200 px-3 py-2 flex items-center gap-2"
              >
                <span class={[
                  "w-1.5 h-1.5 shrink-0",
                  if(h.status == :ok, do: "bg-success", else: "bg-error")
                ]}></span>
                <span class="font-data text-[11px]">{h.app}</span>
                <span
                  :if={h.status != :ok}
                  class="ml-auto font-data text-[11px] uppercase text-error"
                >
                  down
                </span>
                <span
                  :if={h.status == :ok}
                  id={"health-#{h.app}"}
                  class={[
                    "ml-auto font-data text-[11px] whitespace-nowrap",
                    if(supplied_nothing?(@sources[h.app]),
                      do: "text-warning",
                      else: "text-base-content/70"
                    )
                  ]}
                  title="ok: what this source supplied to the snapshot"
                >
                  {health_fact(h.app, @sources[h.app], @now_info)}
                </span>
              </div>
            </div>
          </.panel>

          <%!-- 2. Today's plan --%>
          <.panel id="todays-plan" title="Today's plan" icon="hero-clipboard-document-check">
            <:aside>
              <span class="font-data text-sm text-primary">{@label || "label unknown"}</span>
              <span class="font-data text-[11px] text-base-content/50">
                rules v{TradingPortfolio.Rules.version()}
              </span>
            </:aside>

            <.strip :if={@view_regime} kind={:info} id="viewing-alternative">
              Viewing the alternative for {@view_regime}, not today's plan ({@primary || "unknown"}).
              <button
                type="button"
                phx-click="view_regime"
                phx-value-label=""
                class="ml-2 underline"
              >
                Back to today's plan
              </button>
            </.strip>
            <.strip
              :if={is_nil(@view_regime) and @label_status}
              kind={@label_kind}
              id="label-status"
            >
              {elem(@label_status, 1)}
            </.strip>

            <%= if is_nil(@plan) do %>
              <.answer heading="Regime label unknown" icon="hero-question-mark-circle">
                trading_signal gave no label. Every label's plan is under Alternatives by regime.
              </.answer>
            <% else %>
              <div class="flex flex-wrap items-center gap-3">
                <h3 class="text-xs uppercase tracking-wider text-base-content/70">
                  Running in trading_live
                </h3>
                <.segmented
                  id="live-fills-toggle"
                  event="live_fills"
                  value={@live_fills}
                  options={[{:all, "All fills"}, {:real, "Real fills"}]}
                />
                <span class="font-data text-[11px] text-base-content/50">
                  live levels from {if @live_fills == :all, do: "all fills", else: "real fills"}
                </span>
              </div>

              <%= cond do %>
                <% is_nil(@plan.live) -> %>
                  <.answer heading="Live now: unknown" icon="hero-signal-slash">
                    trading_live is down, so what is running is unknown. No keep or pause suggestions.
                  </.answer>
                <% running(@plan) == [] -> %>
                  <.answer heading="Nothing running in trading_live" />
                <% true -> %>
                  <.running_summary plan={@plan} />
                  <div class="overflow-x-auto">
                    <table class="w-full text-xs" id="live-table">
                      <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
                        <tr class="border-b border-base-300">
                          <th class="text-left py-1 pr-3">Strategy</th>
                          <th class="text-left py-1 pr-3">Paper</th>
                          <th class="text-left py-1 pr-3">Live</th>
                          <th class="text-left py-1 pr-3">Combined</th>
                          <th class="text-left py-1 pr-3">Regime fit</th>
                          <th class="text-right py-1 pr-3">Today</th>
                          <th class="text-left py-1">Suggestion</th>
                        </tr>
                      </thead>
                      <tbody>
                        <tr
                          :for={r <- running(@plan)}
                          id={"live-#{r.record.version_id}"}
                          class="border-b border-base-300/60 align-top"
                        >
                          <td class="py-2 pr-3">
                            <.strategy
                              name={r.record.name}
                              app={:trading_live}
                              version_id={r.record.version_id}
                              mode={r.record[:mode]}
                            />
                            <div
                              :for={n <- r.notes}
                              class="font-data text-[11px] text-base-content/50 mt-1"
                            >
                              {n}
                            </div>
                          </td>
                          <td class="py-2 pr-3">
                            <.cell_summary cell={r.paper_cell} />
                            <div
                              :if={is_nil(r.paper_cell) and r.paper_missing}
                              class="font-data text-[10px] text-base-content/50 max-w-56"
                            >
                              {r.paper_missing}
                            </div>
                          </td>
                          <td class="py-2 pr-3">
                            <.cell_summary cell={r.live_cell} danger={r.diverging?} />
                            <div class="font-data text-[10px] text-base-content/40">
                              {if @live_fills == :all, do: "all fills", else: "real fills"}
                            </div>
                          </td>
                          <td class="py-2 pr-3">
                            <span title="paper until live has the sample floor, then the more cautious of the two; a sign conflict caps at Thin; paper + / live - is never keep">
                              <.level_badge level={r.level} />
                            </span>
                            <.tag :if={r.diverging?} color="warning">diverging</.tag>
                          </td>
                          <td class="py-2 pr-3"><.fit_cell row={r} regime={@plan.regime} /></td>
                          <td class="py-2 pr-3 text-right"><.today_cell today={r.today} /></td>
                          <td class="py-2"><.action_badge action={r.action} /></td>
                        </tr>
                      </tbody>
                    </table>
                  </div>
                  <.answer
                    :if={@plan.changes == []}
                    heading={"No changes suggested for #{@plan.regime}"}
                  />
              <% end %>

              <h3 class="text-xs uppercase tracking-wider text-base-content/70 pt-2">
                On paper: candidates and watch
              </h3>
              <%= if @plan.candidates == [] do %>
                <.answer heading={"No paper candidates for #{@plan.regime}"}>
                  No version on paper has Strong or Leaning evidence in this regime.
                </.answer>
              <% else %>
                <div class="overflow-x-auto">
                  <table class="w-full text-xs" id="candidates-table">
                    <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
                      <tr class="border-b border-base-300">
                        <th class="text-left py-1 pr-3">Strategy</th>
                        <th class="text-left py-1 pr-3">Regime evidence</th>
                        <th class="text-left py-1 pr-3">Level</th>
                        <th class="text-left py-1">Suggestion</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr
                        :for={r <- @plan.candidates}
                        id={"paper-#{r.record.version_id}"}
                        class="border-b border-base-300/60 align-top"
                      >
                        <td class="py-2 pr-3">
                          <.strategy
                            name={r.record.name}
                            app={r.record.app}
                            version_id={r.record.version_id}
                          />
                        </td>
                        <td class="py-2 pr-3"><.cell_summary cell={r.cell} /></td>
                        <td class="py-2 pr-3"><.level_badge level={r.level} /></td>
                        <td class="py-2"><.action_badge action={r.action} /></td>
                      </tr>
                    </tbody>
                  </table>
                </div>
              <% end %>

              <p class="font-data text-[11px] text-base-content/50" id="screening">
                Screened {@plan.screening.versions_screened} versions
                ({@plan.screening.cells_screened} regime cells); {@plan.screening.cells_with_full_sample} have a full sample, of which
                about {@plan.screening.could_pass_by_luck} could pass by luck. {@plan.not_listed} paper versions not listed (Thin or Negative).
              </p>
            <% end %>
          </.panel>

          <%!-- 3. Capital view --%>
          <.panel id="capital-view" title="Capital view" icon="hero-banknotes">
            <:aside>
              <.tag color="primary">simulated from past results</.tag>
              <.segmented
                id="levels-toggle"
                event="levels"
                value={@levels}
                options={[{:strong, "Strong only"}, {:exploratory, "Strong + Leaning · exploratory"}]}
              />
            </:aside>

            <%= cond do %>
              <% is_nil(@plan) -> %>
                <.answer heading="No plan to size" icon="hero-question-mark-circle">
                  Pick a label under Alternatives by regime.
                </.answer>
              <% @cap_error -> %>
                <.strip kind={:error}>{@cap_error}</.strip>
              <% true -> %>
                <form
                  id="capital-form"
                  phx-change="capital"
                  phx-submit="capital"
                  class="flex flex-wrap items-end gap-4"
                >
                  <label class="flex flex-col gap-1">
                    <span class="text-[11px] uppercase tracking-wide text-base-content/60">
                      Now (USD) · {if @now_override, do: "what-if", else: @now_info.source}
                    </span>
                    <input
                      type="text"
                      inputmode="decimal"
                      name="now"
                      value={round(@now_capital)}
                      phx-debounce="400"
                      class="input input-sm rounded-none font-data w-36"
                    />
                    <span
                      :if={@now_info.note && !@now_override}
                      id="now-fx-note"
                      class="font-data text-[10px] text-base-content/50"
                    >
                      {@now_info.note}
                    </span>
                  </label>
                  <label class="flex flex-col gap-1">
                    <span class="text-[11px] uppercase tracking-wide text-base-content/60">
                      Compare at (USD)
                    </span>
                    <input
                      type="text"
                      inputmode="decimal"
                      name="compare"
                      value={round(@compare_capital)}
                      phx-debounce="400"
                      class="input input-sm rounded-none font-data w-36"
                    />
                  </label>
                  <div class="flex flex-wrap gap-1" id="presets">
                    <button
                      :for={c <- Capital.presets()}
                      type="button"
                      phx-click="preset"
                      phx-value-capital={c}
                      class={[
                        "px-2 py-1 border font-data text-[11px]",
                        if(round(@compare_capital) == c,
                          do: "border-primary/60 text-primary bg-primary/10",
                          else: "border-base-content/20 text-base-content/60 hover:text-primary"
                        )
                      ]}
                    >
                      {usd(c)}
                    </button>
                  </div>
                  <button
                    type="button"
                    phx-click="reset_capital"
                    class="font-data text-[11px] text-base-content/50 underline"
                  >
                    reset
                  </button>
                  <span class="font-data text-[11px] text-base-content/40">not saved</span>
                </form>

                <%= if @cap_rows == [] do %>
                  <.answer heading={"Nothing fits for #{@plan.regime}"} icon="hero-banknotes">
                    All capital is idle at {usd(@now_view.capital)} and at {usd(@cmp_view.capital)}. {if @levels ==
                                                                                                           :strong,
                                                                                                         do:
                                                                                                           "Strong + Leaning (exploratory) may show more.",
                                                                                                         else:
                                                                                                           ""}
                  </.answer>
                <% else %>
                  <div class="overflow-x-auto">
                    <table class="w-full text-xs" id="capital-table">
                      <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
                        <tr class="border-b border-base-300">
                          <th class="text-left py-1 pr-3">Strategy</th>
                          <th class="text-left py-1 pr-3">
                            Now · <span class="font-data">{usd(@now_view.capital)}</span>
                          </th>
                          <th class="text-left py-1">
                            {if @cmp_view.capital == Capital.target_capital(),
                              do: "Target",
                              else: "Compare"} ·
                            <span class="font-data">{usd(@cmp_view.capital)}</span>
                          </th>
                        </tr>
                      </thead>
                      <tbody>
                        <tr :for={row <- @cap_rows} class="border-b border-base-300/60 align-top">
                          <td class="py-2 pr-3">
                            <.strategy
                              name={row.profile.name}
                              app={row.profile.app}
                              version_id={row.profile.version_id}
                              mode={row.profile.mode}
                            />
                            <div class="mt-1">
                              <.level_badge
                                level={row.profile.level}
                                exploratory={@levels == :exploratory}
                              />
                            </div>
                            <%!-- E(R) stays in its own app's unit and its own row: R is never
                                 put in a column that mixes apps (DESIGN.md). --%>
                            <div class="font-data text-[11px] text-base-content/60 mt-1">
                              E(R) <.signed value={row.profile.shrunk_r} /> {unit(row.profile.r_unit)}
                            </div>
                          </td>
                          <td class="py-2 pr-3"><.capital_cell cell={row.now} /></td>
                          <td class="py-2"><.capital_cell cell={row.cmp} /></td>
                        </tr>
                      </tbody>
                    </table>
                  </div>
                <% end %>

                <div class="grid grid-cols-1 md:grid-cols-2 gap-px bg-base-300 border border-base-300">
                  <.totals :for={v <- [@now_view, @cmp_view]} view={v} />
                </div>

                <div :if={@compare && @cap_rows != []} id="now-to-target" class="space-y-1">
                  <h3 class="text-xs uppercase tracking-wider text-base-content/70">
                    From {usd(@now_view.capital)} to {usd(@cmp_view.capital)}
                  </h3>
                  <p
                    :if={@compare.added == [] and @compare.grown == [] and @compare.dropped == []}
                    class="font-data text-xs text-base-content/50"
                  >
                    No change.
                  </p>
                  <p :for={a <- @compare.added} class="font-data text-xs">
                    <span class="text-success">+ added</span>
                    {a.name} <span class="text-base-content/50 select-all">{a.version_id}</span>
                    <.copy_id value={a.version_id} />
                    {if a.at_capital, do: "from #{usd(a.at_capital)}", else: ""}
                  </p>
                  <p :for={g <- @compare.grown} class="font-data text-xs">
                    <span class="text-primary">↑ grows</span>
                    {g.name} <span class="text-base-content/50 select-all">{g.version_id}</span>
                    <.copy_id value={g.version_id} />
                    {g.units_now} → {g.units_target}
                    {if g.next_unit_at_capital,
                      do: "(next unit at #{usd(g.next_unit_at_capital)})",
                      else: ""}
                  </p>
                  <p :for={d <- @compare.dropped} class="font-data text-xs">
                    <span class="text-error">− dropped</span>
                    {d.name} <span class="text-base-content/50 select-all">{d.version_id}</span>
                    <.copy_id value={d.version_id} />
                  </p>
                </div>

                <div
                  :if={@cmp_view.no_fit != [] or @cmp_view.skipped != []}
                  class="space-y-1"
                  id="did-not-fit"
                >
                  <h3 class="text-xs uppercase tracking-wider text-base-content/70">
                    Didn't fit at {usd(@cmp_view.capital)}
                  </h3>
                  <div :for={n <- @cmp_view.no_fit} class="flex flex-wrap gap-x-2 font-data text-xs">
                    <span>{n.profile.name}</span>
                    <span class="text-base-content/50 select-all">{n.profile.version_id}</span>
                    <.copy_id value={n.profile.version_id} />
                    <span class="text-warning">
                      one unit breaks {limit_text(n.limit)}; needs {usd(n.min_capital)}
                    </span>
                  </div>
                  <div :for={s <- @cmp_view.skipped} class="flex flex-wrap gap-x-2 font-data text-xs">
                    <span>{s.profile.name}</span>
                    <span class="text-base-content/50 select-all">{s.profile.version_id}</span>
                    <.copy_id value={s.profile.version_id} />
                    <span class="text-warning">{s.reason}</span>
                  </div>
                </div>

                <details :if={@cmp_view.unavailable != []} id="cannot-size">
                  <summary class="cursor-pointer text-xs uppercase tracking-wider text-base-content/70">
                    Can't size: {length(@cmp_view.unavailable)} eligible paper versions
                  </summary>
                  <p class="font-data text-[11px] text-base-content/50 mt-1">
                    Their apps don't yet serve closed trades with size and dollars at risk
                    (handoffs in docs/handoffs/).
                  </p>
                  <div
                    :for={p <- @cmp_view.unavailable}
                    class="flex flex-wrap gap-x-2 font-data text-xs mt-1"
                  >
                    <.level_badge level={p.level} exploratory={@levels == :exploratory} />
                    <span>{p.name}</span>
                    <span class="text-primary/80">{p.app}</span>
                    <span class="text-base-content/50 select-all">{p.version_id}</span>
                    <.copy_id value={p.version_id} />
                  </div>
                </details>

                <div class="overflow-x-auto" id="preset-table">
                  <h3 class="text-xs uppercase tracking-wider text-base-content/70 mb-1">
                    Across presets
                  </h3>
                  <table class="w-full text-xs font-data">
                    <thead class="text-[11px] uppercase tracking-wide text-base-content/50 font-sans">
                      <tr class="border-b border-base-300">
                        <th class="text-left py-1 pr-3">Capital</th>
                        <th class="text-right py-1 pr-3">Fits</th>
                        <th class="text-right py-1 pr-3">$/session</th>
                        <th class="text-right py-1 pr-3">Worst session</th>
                        <th class="text-right py-1 pr-3">Idle</th>
                        <th class="text-left py-1">Next unlocked</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr :for={p <- @preset_rows} class="border-b border-base-300/60">
                        <td class="py-1 pr-3">{usd(p.capital)}</td>
                        <td class="py-1 pr-3 text-right">{p.fits}</td>
                        <td class="py-1 pr-3 text-right">
                          <.signed value={p.expected_per_session} format={:usd2} />
                        </td>
                        <td class="py-1 pr-3 text-right">
                          <.signed value={p.worst_session} format={:usd2} />
                        </td>
                        <td class="py-1 pr-3 text-right">{usd(p.idle_capital)}</td>
                        <td class="py-1">
                          <%= if p.next_unlocked do %>
                            {p.next_unlocked.name}
                            <span class="text-base-content/50 select-all">
                              {p.next_unlocked.version_id}
                            </span>
                            <.copy_id value={p.next_unlocked.version_id} />
                            at {usd(p.next_unlocked.at_capital)}
                          <% else %>
                            <span class="text-base-content/30">—</span>
                          <% end %>
                        </td>
                      </tr>
                    </tbody>
                  </table>
                </div>

                <details id="limits" open={edited?(@limit_overrides)}>
                  <summary class="cursor-pointer text-xs uppercase tracking-wider text-base-content/70">
                    Limits {if edited?(@limit_overrides),
                      do: "· what-if edits applied",
                      else: "· trading_live's, read at snapshot time"}
                  </summary>
                  <form
                    :if={@base_limits}
                    id="limits-form"
                    phx-change="limits"
                    phx-submit="limits"
                    class="mt-2 space-y-2"
                  >
                    <div class="flex flex-wrap gap-4">
                      <.limit_input
                        :for={
                          {k, label} <- [
                            risk_per_trade: "Risk per trade",
                            max_open_risk: "Open risk",
                            max_gross_notional: "Gross notional"
                          ]
                        }
                        name={"limits[#{k}]"}
                        label={label}
                        value={@limit_form[to_string(k)]}
                        base={@base_limits[k]}
                      />
                    </div>
                    <div :for={b <- @base_limits.buckets} class="flex flex-wrap items-end gap-4">
                      <span class="font-data text-[11px] text-base-content/60 w-24">
                        bucket {b.name}
                      </span>
                      <.limit_input
                        name={"limits[buckets][#{b.name}][max_open_risk]"}
                        label="Open risk"
                        value={get_in(@limit_form, ["buckets", b.name, "max_open_risk"])}
                        base={b.max_open_risk}
                      />
                      <.limit_input
                        name={"limits[buckets][#{b.name}][max_gross_notional]"}
                        label="Gross notional"
                        value={get_in(@limit_form, ["buckets", b.name, "max_gross_notional"])}
                        base={b.max_gross_notional}
                      />
                    </div>
                    <div class="flex items-center gap-3 font-data text-[11px] text-base-content/50">
                      <span>Percent of capital. Blank keeps trading_live's value. Not saved.</span>
                      <button type="button" phx-click="reset_limits" class="underline">reset</button>
                    </div>
                  </form>
                </details>
            <% end %>
          </.panel>

          <%!-- 4. Alternatives by regime --%>
          <.panel id="alternatives" title="Alternatives by regime" icon="hero-arrows-right-left">
            <:aside>
              <span class="font-data text-[11px] text-base-content/50">
                today's label isn't known before the open
              </span>
            </:aside>
            <div class="overflow-x-auto">
              <table class="w-full text-xs">
                <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
                  <tr class="border-b border-base-300">
                    <th class="text-left py-1 pr-3">Label</th>
                    <th class="text-right py-1 pr-3">Keep</th>
                    <th class="text-right py-1 pr-3">Consider pausing</th>
                    <th class="text-right py-1 pr-3">Candidates</th>
                    <th class="text-right py-1 pr-3">Watch</th>
                    <th class="text-right py-1 pr-3">Fits at Now</th>
                    <th class="text-left py-1">Top candidates</th>
                    <th></th>
                  </tr>
                </thead>
                <tbody>
                  <tr
                    :for={alt <- @alternatives}
                    id={"alt-#{alt.label}"}
                    class="border-b border-base-300/60 align-top"
                  >
                    <td class="py-2 pr-3 font-data text-primary">
                      {alt.label}
                      <span :if={alt.primary?} class="text-[10px] text-base-content/50">
                        (today's)
                      </span>
                    </td>
                    <td class="py-2 pr-3 text-right font-data">{count(alt.plan.live, :keep)}</td>
                    <td class="py-2 pr-3 text-right font-data">
                      {count(alt.plan.live, :consider_pausing)}
                    </td>
                    <td class="py-2 pr-3 text-right font-data">
                      {count(alt.plan.candidates, :candidate)}
                    </td>
                    <td class="py-2 pr-3 text-right font-data">
                      {count(alt.plan.candidates, :watch)}
                    </td>
                    <td class="py-2 pr-3 text-right font-data">{alt.fits_now || "—"}</td>
                    <td class="py-2 pr-3">
                      <div
                        :for={c <- Enum.take(alt.plan.candidates, 3)}
                        class="flex flex-wrap items-center gap-x-2 text-[11px]"
                      >
                        <.level_badge level={c.level} />
                        <span>{c.record.name}</span>
                        <span class="font-data text-primary/80">{c.record.app}</span>
                        <span class="font-data text-base-content/50 select-all">
                          {c.record.version_id}
                        </span>
                        <.copy_id value={c.record.version_id} />
                      </div>
                      <span
                        :if={alt.plan.candidates == []}
                        class="font-data text-[11px] text-base-content/40"
                      >
                        none
                      </span>
                    </td>
                    <td class="py-2 text-right">
                      <button
                        type="button"
                        phx-click="view_regime"
                        phx-value-label={if alt.primary?, do: "", else: alt.label}
                        class="font-data text-[11px] text-base-content/60 hover:text-primary underline whitespace-nowrap"
                      >
                        view plan
                      </button>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
            <.level_legend />
          </.panel>

          <%!-- 5. Changes since yesterday --%>
          <.panel id="changes" title="Changes since yesterday" icon="hero-clock">
            <:aside>
              <span :if={@prev_run} class="font-data text-[11px] text-base-content/50">
                vs {@prev_run.kind} · {ny_time(@prev_run.taken_at)}
              </span>
            </:aside>
            <%= cond do %>
              <% is_nil(@prev_run) -> %>
                <.answer heading="No earlier session to compare" icon="hero-clock">
                  The first snapshot from a previous session becomes the baseline.
                </.answer>
              <% is_nil(@diff) -> %>
                <.answer heading="No plan to compare" icon="hero-question-mark-circle" />
              <% true -> %>
                <.strip :if={@diff.rules_changed} kind={:warning}>
                  Rules changed from v{@diff.rules_changed.from} to v{@diff.rules_changed.to}:
                  differences below may come from the rules, not from new results.
                </.strip>
                <%= if PlanDiff.empty?(@diff) do %>
                  <.answer heading={"No changes since yesterday for #{@label}"} />
                <% else %>
                  <.diff_rows :if={@diff.live} title="Running in trading_live" rows={@diff.live} />
                  <.diff_rows title="On paper" rows={@diff.paper} />
                <% end %>
            <% end %>
          </.panel>

          <%!-- 6. Track record --%>
          <.panel id="track-record" title="Track record" icon="hero-chart-bar">
            <:aside>
              <.tag :if={@track.summary.status == :beats_all} color="success">
                ahead of all three
              </.tag>
              <.tag :if={@track.summary.status == :unproven} color="warning">unproven</.tag>
            </:aside>
            <.track_record track={@track} />
          </.panel>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  # --- small components ----------------------------------------------

  attr :track, :map, required: true

  defp track_record(assigns) do
    assigns = assign(assigns, s: assigns.track.summary)

    ~H"""
    <div class="space-y-3" id="track-record-body">
      <.answer
        heading={if @s.status == :beats_all, do: "Ahead of all three", else: "Unproven"}
        icon="hero-scale"
      >
        <span :if={@s.status == :unproven} id="track-reasons">
          {Enum.join(@s.reasons, "; ")}.
        </span>
        <span :if={@s.status == :beats_all}>
          Following the plan is ahead of what was actually live, everything eligible switched on
          equally, and nothing on, over {@s.sessions} sessions.
        </span>
        Each plan is stored before the open and judged at Now. Every trade counts at the same
        dollars at risk, so this compares which strategies were on, not their size. "Actually
        live" includes trading_live's simulated fills, like the running strategies above.
      </.answer>

      <div :if={@s.sessions > 0} class="overflow-x-auto">
        <table class="w-full text-xs" id="track-totals">
          <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
            <tr class="border-b border-base-300">
              <th class="text-left py-1 pr-3">Over {@s.sessions} sessions</th>
              <th class="text-right py-1 pr-3">Total</th>
              <th class="text-right py-1">Per session</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={
                {key, label} <- [
                  plan: "Following the plan",
                  actual: "Actually live",
                  equal: "Everything eligible, equally",
                  nothing: "Nothing on"
                ]
              }
              id={"track-total-#{key}"}
              class="border-b border-base-300/60"
            >
              <td class="py-1.5 pr-3">{label}</td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={@s.totals[key]} format={:usd2} />
              </td>
              <td class="py-1.5 text-right">
                <.signed value={@s.per_session[key]} format={:usd2} />
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div :if={@track.results != [] or @track.provisional} class="overflow-x-auto">
        <table class="w-full text-xs" id="track-sessions">
          <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
            <tr class="border-b border-base-300">
              <th class="text-left py-1 pr-3">Session</th>
              <th class="text-left py-1 pr-3">Planned for</th>
              <th class="text-right py-1 pr-3">Plan</th>
              <th class="text-right py-1 pr-3">Actually live</th>
              <th class="text-right py-1 pr-3">Eligible, equally</th>
              <th class="text-right py-1 pr-3">Trades</th>
              <th class="text-left py-1">Notes</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :if={@track.provisional}
              id="track-provisional"
              class="border-b border-base-300/60 text-base-content/70"
            >
              <td class="py-1.5 pr-3 font-data">
                {@track.provisional.session_date}
                <.tag color="info">provisional</.tag>
              </td>
              <td class="py-1.5 pr-3 font-data">{@track.stored_today.regime_label}</td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={@track.provisional.plan_usd} format={:usd2} />
              </td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={@track.provisional.actual_usd} format={:usd2} />
              </td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={@track.provisional.equal_usd} format={:usd2} />
              </td>
              <td class="py-1.5 pr-3 text-right font-data">
                {@track.provisional.trades["session"]}
              </td>
              <td class="py-1.5 text-[11px]">
                final after the next session's close, once overnight trades have closed
              </td>
            </tr>
            <tr
              :for={r <- Enum.take(@track.results, 30)}
              id={"track-#{r.session_date}"}
              class={["border-b border-base-300/60", !r.counted && "text-base-content/50"]}
            >
              <td class="py-1.5 pr-3 font-data">{r.session_date}</td>
              <td class="py-1.5 pr-3 font-data">{@track.labels[r.session_date]}</td>
              <td class="py-1.5 pr-3 text-right"><.signed value={r.plan_usd} format={:usd2} /></td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={r.actual_usd} format={:usd2} />
              </td>
              <td class="py-1.5 pr-3 text-right"><.signed value={r.equal_usd} format={:usd2} /></td>
              <td class="py-1.5 pr-3 text-right font-data">{r.trades["session"]}</td>
              <td class="py-1.5 text-[11px]">
                <.tag :if={!r.counted} color="warning">not counted</.tag>
                {Enum.join(r.notes, "; ")}
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.variant_board track={@track} />

      <p
        :if={@track.results == [] and is_nil(@track.provisional)}
        class="text-xs text-base-content/60"
        id="track-empty"
      >
        Nothing measured yet. Each trading day's plan is stored at 08:45 and measured after the
        next session's close.
        <span :if={is_nil(@track.stored_today)}>No plan is stored for today yet.</span>
      </p>
    </div>
    """
  end

  # Several plans scored the same way every session, best total first.
  attr :track, :map, required: true

  defp variant_board(assigns) do
    assigns = assign(assigns, b: assigns.track.variants, today: assigns.track[:variants_today])

    ~H"""
    <div id="track-variants" class="space-y-2">
      <div class="flex flex-wrap items-center gap-3">
        <h3 class="text-xs uppercase tracking-wider text-base-content/70">Plan variants</h3>
        <span class="font-data text-[11px] text-base-content/50">
          {@b.sessions} of {TradingPortfolio.TrackRecord.sessions_needed()} sessions · same dollars at risk per trade · a leader means nothing before 20
          <span :if={@b.skipped > 0}>
            · {@b.skipped} older session(s) left out: their plan predates regime fit
          </span>
        </span>
      </div>
      <div class="overflow-x-auto">
        <table class="w-full text-xs">
          <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
            <tr class="border-b border-base-300">
              <th class="text-left py-1 pr-3">Variant</th>
              <th class="text-left py-1 pr-3">Switches on</th>
              <th class="text-right py-1 pr-3">Total</th>
              <th class="text-right py-1 pr-3">Per session</th>
              <th class="text-right py-1 pr-3">Worst session</th>
              <th class="text-right py-1">Today so far</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={v <- @b.rows}
              id={"variant-#{v.key}"}
              class="border-b border-base-300/60 align-top"
            >
              <td class="py-1.5 pr-3 whitespace-nowrap">
                {v.name}
                <.tag :if={@b.leader == v.key and @b.sessions > 0} color="info">leading</.tag>
              </td>
              <td class="py-1.5 pr-3 text-[11px] text-base-content/60">{v.rule}</td>
              <td class="py-1.5 pr-3 text-right">
                <.signed :if={@b.sessions > 0} value={v.total} format={:usd2} />
                <span :if={@b.sessions == 0} class="font-data text-base-content/30">—</span>
              </td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={v.per_session} format={:usd2} />
              </td>
              <td class="py-1.5 pr-3 text-right"><.signed value={v.worst} format={:usd2} /></td>
              <td class="py-1.5 text-right">
                <.signed
                  :if={@today && is_number(@today[v.key])}
                  value={@today[v.key]}
                  format={:usd2}
                />
                <span
                  :if={@today && is_nil(@today[v.key])}
                  class="font-data text-[10px] text-base-content/40"
                  title="today's stored plan predates regime fit"
                >
                  n/a
                </span>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  # One line over the running table: how many strategies fit today's
  # label, how many are running off-regime, and what they did today.
  attr :plan, :map, required: true

  defp running_summary(assigns) do
    rows = running(assigns.plan)
    by_fit = Enum.frequencies_by(rows, & &1.fit)

    assigns =
      assign(assigns,
        count: length(rows),
        fits: Map.get(by_fit, :fits, 0),
        off: Map.get(by_fit, :off_regime, 0),
        unproven: Map.get(by_fit, :unproven, 0),
        closes: rows |> Enum.map(& &1.today.closes) |> Enum.sum(),
        pnl: rows |> Enum.map(& &1.today.pnl_net) |> Enum.sum(),
        as_of:
          assigns.plan.built_at
          |> DateTime.shift_zone!("America/New_York")
          |> Calendar.strftime("%H:%M ET")
      )

    ~H"""
    <div id="running-summary" class="font-data text-[11px] text-base-content/70">
      {@count} running · <span class="text-info">{@fits} fit {@plan.regime}</span>
      · <span class={@off > 0 && "text-warning"}>{@off} off-regime</span>
      · {@unproven} unproven in any regime
      · today ({@plan.session_date}): {@closes} closed trades, <.signed value={@pnl} format={:usd2} />
      net, as of the snapshot at {@as_of}
    </div>
    """
  end

  attr :row, :map, required: true
  attr :regime, :string, required: true

  defp fit_cell(assigns) do
    ~H"""
    <div class="flex flex-col gap-1">
      <span :if={@row.fit == :fits}>
        <.tag color="info" title={"Strong or Leaning in #{@regime}"}>fits today</.tag>
      </span>
      <span :if={@row.fit == :off_regime}>
        <.tag color="warning" title={"not Strong or Leaning in #{@regime}"}>off-regime</.tag>
      </span>
      <span :if={@row.fit == :unproven}>
        <.tag title="Strong or Leaning in no regime yet">unproven</.tag>
      </span>
      <span
        :if={@row.meant_for != []}
        class="font-data text-[10px] text-base-content/50"
        title="labels where this strategy's evidence is Strong or Leaning"
      >
        for {Enum.join(@row.meant_for, ", ")}
      </span>
    </div>
    """
  end

  attr :today, :map, required: true

  defp today_cell(%{today: %{closes: 0}} = assigns) do
    ~H"""
    <span class="font-data text-base-content/30" title="no trades closed today yet">—</span>
    """
  end

  defp today_cell(assigns) do
    ~H"""
    <div class="font-data text-[11px] whitespace-nowrap">
      <div>{@today.closes} closed</div>
      <div><.signed value={@today.r} /> R</div>
      <div><.signed value={@today.pnl_net} format={:usd2} /></div>
    </div>
    """
  end

  attr :cell, :any, required: true
  attr :danger, :boolean, default: false

  defp cell_summary(%{cell: nil} = assigns) do
    ~H"""
    <span class="font-data text-base-content/30" title="no record">—</span>
    """
  end

  defp cell_summary(assigns) do
    ~H"""
    <div class="space-y-0.5">
      <div class="flex flex-wrap items-center gap-1">
        <.level_badge level={@cell.level} />
        <.tag :if={@cell.fragile?} color="warning" title="negative without its best 3 sessions">
          fragile
        </.tag>
      </div>
      <div class={[
        "font-data text-[11px]",
        if(@danger, do: "text-error", else: "text-base-content/70")
      ]}>
        {@cell.closes} closes / {@cell.sessions} sessions ·
        <span title="average net R per session in this regime">mean</span>
        <.signed value={@cell.regime_mean} force={if @danger, do: "error"} /> ·
        <span title="this regime's mean blended with the strategy's mean across all regimes, weighted by sessions: 10 sessions here count as much as the overall mean">
          blended
        </span>
        <.signed value={@cell.shrunk_mean} force={if @danger, do: "error"} /> · lcb
        <.signed value={@cell.lcb95_adjusted} force={if @danger, do: "error"} />
      </div>
      <div class="font-data text-[10px] text-base-content/40">
        {@cell.app} · {unit(@cell.r_unit)}
      </div>
    </div>
    """
  end

  attr :cell, :any, required: true

  defp capital_cell(%{cell: {:in, _, _}} = assigns) do
    {:in, s, e} = assigns.cell
    assigns = assign(assigns, s: s, e: e)

    ~H"""
    <div class="font-data text-[11px] space-y-0.5">
      <div>
        size <span class="text-base-content">{@s.units}</span>
        <.tag :if={@s.fills_untested} color="warning" title="above the largest size actually traded">
          fills untested
        </.tag>
      </div>
      <div class="text-base-content/70">capital {usd(@e.peak_capital)} · risk {usd2(@s.risk)}</div>
      <div>
        <.signed value={@e.expected} format={:usd2} />/session
        <span class="text-base-content/50">
          [lower <.signed value={@e.lower} format={:usd2} />]
        </span>
      </div>
    </div>
    """
  end

  defp capital_cell(assigns) do
    ~H"""
    <span class="font-data text-[11px] text-base-content/50">{elem(@cell, 1)}</span>
    """
  end

  attr :view, :map, required: true

  defp totals(assigns) do
    ~H"""
    <dl class="bg-base-200 px-3 py-2 grid grid-cols-2 gap-x-4 gap-y-0.5 text-[11px]">
      <dt class="col-span-2 uppercase tracking-wide text-base-content/60">
        Totals at <span class="font-data">{usd(@view.capital)}</span>
      </dt>
      <dt class="text-base-content/50">Capital used</dt>
      <dd class="font-data">{usd(@view.totals.capital_used)}</dd>
      <dt class="text-base-content/50">Idle</dt>
      <dd class="font-data">{usd(@view.totals.idle_capital)}</dd>
      <dt class="text-base-content/50">Open risk (peak)</dt>
      <dd class="font-data">{usd2(@view.totals.peak_open_risk)}</dd>
      <dt class="text-base-content/50">Expected $/session</dt>
      <dd class="font-data">
        <.signed value={@view.totals.expected_per_session} format={:usd2} />
        <span class="text-base-content/50">
          [lower <.signed value={@view.totals.lower_per_session} format={:usd2} />]
        </span>
      </dd>
      <dt class="text-base-content/50">Worst session</dt>
      <dd><.signed value={@view.totals.worst_session} format={:usd2} /></dd>
      <dt class="text-base-content/50">Worst 5 sessions</dt>
      <dd class="font-data" phx-no-format><span :for={{x, i} <- Enum.with_index(@view.totals.worst_5_sessions)}>{if i > 0, do: ", "}<.signed value={x} format={:usd2} /></span></dd>
    </dl>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: nil
  attr :base, :any, default: nil

  defp limit_input(assigns) do
    ~H"""
    <label class="flex flex-col gap-1">
      <span class="text-[11px] uppercase tracking-wide text-base-content/60">
        {@label} <span class="font-data normal-case">({pct(@base)})</span>
      </span>
      <input
        type="text"
        inputmode="decimal"
        name={@name}
        value={@value}
        placeholder={@base && pct(@base) |> String.trim_trailing("%")}
        phx-debounce="400"
        class="input input-sm rounded-none font-data w-28"
      />
    </label>
    """
  end

  attr :title, :string, required: true
  attr :rows, :map, required: true

  defp diff_rows(assigns) do
    ~H"""
    <div class="space-y-1">
      <h3 class="text-xs uppercase tracking-wider text-base-content/70">{@title}</h3>
      <p
        :if={@rows.added == [] and @rows.removed == [] and @rows.changed == []}
        class="font-data text-xs text-base-content/50"
      >
        No change.
      </p>
      <div :for={c <- @rows.changed} class="flex flex-wrap items-center gap-2 text-xs">
        <.strategy
          name={c.row.record.name}
          app={c.row.record[:app] || :trading_live}
          version_id={c.row.record.version_id}
        />
        <.level_badge level={c.from.level} />
        <.action_badge action={c.from.action} />
        <span class="font-data text-base-content/50">→</span>
        <.level_badge level={c.to.level} />
        <.action_badge action={c.to.action} />
      </div>
      <div :for={r <- @rows.added} class="flex flex-wrap items-center gap-2 text-xs">
        <span class="font-data text-success">+ new</span>
        <.strategy
          name={r.record.name}
          app={r.record[:app] || :trading_live}
          version_id={r.record.version_id}
        />
        <.level_badge level={r.level} />
        <.action_badge action={r.action} />
      </div>
      <div :for={r <- @rows.removed} class="flex flex-wrap items-center gap-2 text-xs">
        <span class="font-data text-error">− no longer listed</span>
        <.strategy
          name={r.record.name}
          app={r.record[:app] || :trading_live}
          version_id={r.record.version_id}
        />
      </div>
    </div>
    """
  end
end
