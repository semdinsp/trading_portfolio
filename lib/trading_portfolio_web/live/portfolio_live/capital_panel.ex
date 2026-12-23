defmodule TradingPortfolioWeb.PortfolioLive.CapitalPanel do
  @moduledoc """
  The capital view panel of the plan page.
  """
  use TradingPortfolioWeb, :html

  import TradingPortfolioWeb.PortfolioComponents
  import TradingPortfolioWeb.PortfolioLive.View

  alias TradingPortfolio.{Capital}

  attr :base_limits, :any, required: true
  attr :cap_error, :any, required: true
  attr :cap_rows, :any, required: true
  attr :cmp_view, :any, required: true
  attr :compare, :any, required: true
  attr :compare_capital, :any, required: true
  attr :levels, :any, required: true
  attr :limit_form, :any, required: true
  attr :limit_overrides, :any, required: true
  attr :now_capital, :any, required: true
  attr :now_info, :any, required: true
  attr :now_override, :any, required: true
  attr :now_view, :any, required: true
  attr :plan, :any, required: true
  attr :preset_rows, :any, required: true

  def capital_view(assigns) do
    ~H"""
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
                        else: "Compare"} · <span class="font-data">{usd(@cmp_view.capital)}</span>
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
                        E(R) <.signed value={row.profile.blended_r} /> {unit(row.profile.r_unit)}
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
end
