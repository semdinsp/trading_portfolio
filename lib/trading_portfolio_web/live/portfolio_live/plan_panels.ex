defmodule TradingPortfolioWeb.PortfolioLive.PlanPanels do
  @moduledoc """
  The plan page panels that come from the plan: source health, today's plan,
  alternatives by regime, and changes since yesterday.
  """
  use TradingPortfolioWeb, :html

  import TradingPortfolioWeb.PortfolioComponents
  import TradingPortfolioWeb.PortfolioLive.View

  alias TradingPortfolio.{Plan, PlanDiff}

  attr :check, :any, default: nil
  attr :health, :any, required: true
  attr :checking, :any, default: nil
  attr :check_note, :any, default: nil
  attr :now, :any, required: true
  attr :now_info, :any, required: true
  attr :plan, :any, required: true
  attr :run, :any, required: true
  attr :sources, :any, required: true
  attr :stale, :any, required: true

  def source_health(assigns) do
    ~H"""
    <.panel id="source-health" title="Source health" icon="hero-signal">
      <:aside>
        <span class="font-data text-[11px] text-base-content/60">
          snapshot {@run.kind} · {ny_time(@run.taken_at)} · next {clock(
            TradingPortfolio.Schedule.next_snapshot(@now),
            @now
          )}
        </span>
        <.check_now checking={@checking} note={@check_note} />
      </:aside>
      <.strip :if={@stale} kind={:error} id="stale-strip">{@stale}</.strip>
      <.strip
        :for={h <- (@plan && @plan.health) || @health}
        :if={h.status != :ok}
        kind={:error}
      >
        <span class="uppercase">{h.app}</span>
        was down at {clock(@run.taken_at, @now)} — missing {missing(h.app)}.
        <span class="text-error/70">{h.error}</span>
      </.strip>
      <.strip :for={w <- plan_warnings(@plan, @check)} kind={:warning}>{w}</.strip>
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
    """
  end

  attr :checking, :any, required: true
  attr :note, :any, required: true

  @doc "Asks for one snapshot of every source (reads only)."
  def check_now(assigns) do
    ~H"""
    <span class="flex items-center gap-2 font-data text-[11px]">
      <span :if={@note} id="check-note" class="text-warning">{@note}</span>
      <button
        type="button"
        id="check-now"
        phx-click="check_now"
        disabled={@checking != nil}
        title="read every source app again and store a new snapshot"
        class="px-2 py-1 border border-primary/60 text-primary disabled:opacity-50"
      >
        {if @checking, do: "Checking…", else: "Check now"}
      </button>
    </span>
    """
  end

  attr :check, :any, default: nil
  attr :label, :any, required: true
  attr :label_kind, :any, required: true
  attr :label_status, :any, required: true
  attr :live_fills, :any, required: true
  attr :plan, :any, required: true
  attr :plan_pnl, :any, required: true
  attr :primary, :any, required: true
  attr :view_regime, :any, required: true

  def todays_plan(assigns) do
    {title, status} = plan_heading(assigns.view_regime, assigns.check)
    assigns = assign(assigns, title: title, status: status)

    ~H"""
    <fieldset
      id="plan-frame"
      data-plan={if @view_regime, do: "alternative", else: "today"}
      class={[
        "border px-3 pb-3 pt-1 min-w-0",
        if(@view_regime, do: "border-info/70 border-dashed", else: "border-primary/60")
      ]}
    >
      <legend
        id="plan-frame-label"
        class={[
          "px-2 font-data text-xs uppercase tracking-wider",
          if(@view_regime, do: "text-info", else: "text-primary")
        ]}
      >
        <%= if @view_regime do %>
          Alternative plan: {@view_regime} · not today's plan (today is {@primary || "unknown"})
        <% else %>
          Today's plan: {@label || "label unknown"}
        <% end %>
      </legend>
      <.panel id="todays-plan" title={@title} icon="hero-clipboard-document-check">
        <:aside>
          <span class="font-data text-sm text-primary">{@label || "label unknown"}</span>
          <span :if={@status} id="plan-status">
            <.tag color={elem(@status, 0)}>{elem(@status, 1)}</.tag>
          </span>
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
          <.subsection
            id="plan-running"
            title={"Running in trading_live · judged for #{@plan.regime}"}
          >
            <:aside>
              <.segmented
                id="live-fills-toggle"
                event="live_fills"
                value={@live_fills}
                options={[{:all, "All fills"}, {:real, "Real fills"}]}
              />
              <span class="font-data text-[11px] text-base-content/50">
                live levels from {if @live_fills == :all, do: "all fills", else: "real fills"}
              </span>
            </:aside>
            <.plan_pnl plan={@plan} pnl={@plan_pnl} />
            <%= cond do %>
              <% is_nil(@plan.live) -> %>
                <.answer heading="Live now: unknown" icon="hero-signal-slash">
                  trading_live is down, so what is running is unknown. No keep or pause suggestions.
                </.answer>
              <% running(@plan) == [] -> %>
                <.answer heading="Nothing running in trading_live" />
              <% true -> %>
                <.running_summary plan={@plan} />
                <p
                  :if={Enum.any?(running(@plan), &outside_plan?/1)}
                  id="outside-plan-legend"
                  class="flex items-center gap-2 font-data text-[11px] text-warning"
                >
                  <span class="inline-block w-3 h-3 border-l-2 border-warning bg-warning/10"></span>
                  Highlighted: running in trading_live but not part of the plan for {@plan.regime} (off-regime or unproven). Listed after the strategies that fit.
                </p>
                <div class="overflow-x-auto">
                  <table class="w-full text-xs" id="live-table">
                    <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
                      <tr class="border-b border-base-300">
                        <th class="text-left py-1 pr-3">Strategy</th>
                        <th class="text-left py-1 pr-3">Paper</th>
                        <th class="text-left py-1 pr-3">Live</th>
                        <th class="text-left py-1 pr-3">Combined</th>
                        <th class="text-left py-1 pr-3">Regime fit</th>
                        <th
                          class="text-right py-1 pr-3"
                          title="today's closed trades on trading_live's simulated fills (paper trading inside trading_live)"
                        >
                          Today · paper
                        </th>
                        <th
                          class="text-right py-1 pr-3"
                          title="today's closed trades on real fills"
                        >
                          Today · live
                        </th>
                        <th class="text-left py-1">Suggestion</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr
                        :for={r <- plan_rows(@plan)}
                        id={"live-#{r.record.version_id}"}
                        class={[
                          "border-b border-base-300/60 align-top",
                          outside_plan?(r) && "bg-warning/5 border-l-2 border-l-warning"
                        ]}
                        data-outside-plan={outside_plan?(r) && "true"}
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
                        <td class="py-2 pr-3 text-right">
                          <.today_cell today={r.today_by_fill.simulated} />
                        </td>
                        <td class="py-2 pr-3 text-right">
                          <.today_cell today={r.today_by_fill.real} />
                        </td>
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
          </.subsection>

          <.subsection id="plan-paper" title={"On paper · candidates and watch for #{@plan.regime}"}>
            <:aside>
              <span class="font-data text-[11px] text-base-content/50">
                part of this plan: candidate = Strong in {@plan.regime}, watch = Leaning
              </span>
            </:aside>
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
          </.subsection>
        <% end %>
      </.panel>
    </fieldset>
    """
  end

  attr :alternatives, :any, required: true

  attr :check, :any, default: nil

  def alternatives(assigns) do
    ~H"""
    <.panel id="alternatives" title="Alternatives by regime" icon="hero-arrows-right-left">
      <:aside>
        <span id="alternatives-today" class="font-data text-[11px] text-base-content/50">
          <%= case @check do %>
            <% %{status: s, label: l} when s in ["confirmed", "switched"] -> %>
              today is <span class="text-primary">{l}</span> ({s} after the open)
            <% _ -> %>
              today's label is confirmed after the open
          <% end %>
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
    """
  end

  attr :diff, :any, required: true
  attr :label, :any, required: true
  attr :prev_run, :any, required: true

  def changes(assigns) do
    ~H"""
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
    """
  end

  # What the plan's own strategies made in the session, in dollars
  # (`Plan.session_pnl/2`). Paper and live fills are never added together.
  attr :plan, :map, required: true
  attr :pnl, :any, required: true

  defp plan_pnl(assigns) do
    assigns = assign(assigns, as_of: as_of(assigns.plan))

    ~H"""
    <div id="plan-pnl" class="border border-base-300 bg-base-200 px-3 py-2 space-y-1">
      <div class="text-[11px] uppercase tracking-wide text-base-content/70">
        Plan P&amp;L · {@plan.session_date} · {@plan.regime}
      </div>
      <%= case @pnl do %>
        <% :before_open -> %>
          <div class="font-data text-[11px] text-base-content/50">
            no trades yet: the latest snapshot ({@as_of}) is from before the open; updates every 15 minutes from 09:45 ET
          </div>
        <% {:unknown, reason} -> %>
          <div class="font-data text-[11px] text-warning">unknown: {reason}</div>
        <% {:ok, %{members: 0}} -> %>
          <div class="font-data text-[11px] text-base-content/50">
            no running strategy fit the plan before the open
          </div>
        <% {:ok, t} -> %>
          <div class="flex flex-wrap items-baseline gap-x-6 gap-y-1">
            <div
              :for={{name, f} <- [{"paper", t.simulated}, {"live", t.real}]}
              id={"plan-pnl-#{name}"}
              class="font-data text-[11px]"
            >
              {name}
              <span class="text-lg font-bold"><.signed value={f.pnl_net} format={:usd2} /></span>
              net · {f.closes} closed
            </div>
          </div>
          <div class="font-data text-[11px] text-base-content/50">
            only the {t.members} running strategies that fit the plan before the open · trades entered and closed by the snapshot at {@as_of}
            <span :if={t.missing > 0} class="text-warning">
              · {t.missing} no longer listed by trading_live, not counted
            </span>
          </div>
      <% end %>
    </div>
    """
  end

  defp as_of(plan),
    do: plan.built_at |> TradingPortfolio.Market.ny() |> Calendar.strftime("%H:%M ET")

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
        paper: Plan.fill_total(rows, :simulated),
        live: Plan.fill_total(rows, :real),
        as_of: as_of(assigns.plan)
      )

    ~H"""
    <div id="running-summary" class="font-data text-[11px] text-base-content/70">
      {@count} running · <span class="text-info">{@fits} fit {@plan.regime}</span>
      · <span class={@off > 0 && "text-warning"}>{@off} off-regime</span>
      · {@unproven} unproven in any regime
      · all running today ({@plan.session_date}):
      <span id="today-paper">
        paper {@paper.closes} closed, <.signed value={@paper.pnl_net} format={:usd2} /> net
      </span>
      ·
      <span id="today-live" class="text-base-content">
        live {@live.closes} closed, <.signed value={@live.pnl_net} format={:usd2} /> net
      </span>
      · as of the snapshot at {@as_of}
    </div>
    """
  end

  attr :row, :map, required: true
  attr :regime, :string, required: true

  defp fit_cell(assigns) do
    ~H"""
    <div class="flex flex-col gap-1">
      <span :if={@row.fit == :fits}>
        <.tag color="info" title={"Strong or Leaning in #{@regime}"}>fits plan</.tag>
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
        <span title={"this regime's mean blended with the strategy's mean across all regimes, weighted by sessions: #{TradingPortfolio.Rules.get(:blend_prior_sessions)} sessions here count as much as the overall mean"}>
          blended
        </span>
        <.signed value={@cell.blended_mean} force={if @danger, do: "error"} /> · lcb
        <.signed value={@cell.lcb95_adjusted} force={if @danger, do: "error"} />
      </div>
      <div class="font-data text-[10px] text-base-content/40">
        {@cell.app} · {unit(@cell.r_unit)}
      </div>
    </div>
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
