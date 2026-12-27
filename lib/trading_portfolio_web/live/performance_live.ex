defmodule TradingPortfolioWeb.PerformanceLive do
  @moduledoc """
  Performance by plan: the last 30 days, all time, and each session of the
  last 30 days. Read-only; figures come from `TradingPortfolio.Performance`.
  """
  use TradingPortfolioWeb, :live_view

  import TradingPortfolioWeb.PortfolioComponents

  alias TradingPortfolio.{Performance, Schedule, Snapshots, TrackRecord}

  @impl true
  def mount(_params, _session, socket) do
    today = Schedule.session_date(DateTime.utc_now())

    {:ok,
     assign(socket,
       page_title: "Performance",
       perf: Performance.load(today),
       current_regime: current_regime(),
       needed: TrackRecord.sessions_needed()
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="space-y-6">
        <.panel id="performance-summary" title="Performance by plan" icon="hero-chart-bar">
          <:aside>
            <span class="font-data text-[11px] text-base-content/50">
              same dollars at risk per trade · counted sessions only
            </span>
          </:aside>
          <div class="space-y-3">
            <p class="text-xs text-base-content/70">
              Each plan is stored before the open and measured after the next session's close.
              Every trade counts at the same dollars at risk, so this compares which strategies
              were on, not their sizes. Fewer than {@needed} sessions is too few to pick a winner.
              <span :if={@perf.not_counted > 0}>
                {@perf.not_counted} session(s) not counted (see the Track record on the Plan page).
              </span>
            </p>
            <.stats_table
              id="perf-last-30"
              title={"Last #{Performance.window_days()} days (since #{@perf.since})"}
              plans={@perf.plans}
              stats={@perf.last_30}
            />
            <.stats_table
              id="perf-all-time"
              title="All time"
              plans={@perf.plans}
              stats={@perf.all_time}
            />
          </div>
        </.panel>

        <.panel id="performance-by-regime" title="By regime" icon="hero-squares-2x2">
          <:aside>
            <span class="font-data text-[11px] text-base-content/50">
              all time · average $ per session (sessions) · filed under the label each plan was made for
            </span>
          </:aside>
          <.regime_matrix
            plans={@perf.plans}
            by_regime={@perf.by_regime}
            all={@perf.all_time}
            current={@current_regime}
          />
        </.panel>

        <.panel id="performance-sessions" title="Each session" icon="hero-calendar-days">
          <:aside>
            <span class="font-data text-[11px] text-base-content/50">
              last {Performance.window_days()} days, newest first
            </span>
          </:aside>
          <p :if={@perf.rows == []} id="perf-empty" class="text-xs text-base-content/60">
            No measured sessions in the last {Performance.window_days()} days. Each trading day's
            plan is stored at 08:45 and measured after the next session's close.
          </p>
          <div :if={@perf.rows != []} class="overflow-x-auto">
            <table class="w-full text-xs" id="perf-sessions">
              <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
                <tr class="border-b border-base-300">
                  <th class="text-left py-1 pr-3">Session</th>
                  <th class="text-left py-1 pr-3">Planned for</th>
                  <th class="text-right py-1 pr-3">Trades</th>
                  <th :for={p <- @perf.plans} class="text-right py-1 pr-3 whitespace-nowrap">
                    {p.name}
                  </th>
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={row <- @perf.rows}
                  id={"perf-#{row.session_date}"}
                  class="border-b border-base-300/60"
                >
                  <td class="py-1.5 pr-3 font-data whitespace-nowrap">{row.session_date}</td>
                  <td class="py-1.5 pr-3 font-data">{row.regime_label || "—"}</td>
                  <td class="py-1.5 pr-3 text-right font-data">{row.trades || "—"}</td>
                  <td :for={p <- @perf.plans} class="py-1.5 pr-3 text-right">
                    <.signed
                      :if={is_number(row.values[p.key])}
                      value={row.values[p.key]}
                      format={:usd2}
                    />
                    <span
                      :if={!is_number(row.values[p.key])}
                      class="font-data text-[10px] text-base-content/40"
                      title="this session's stored plan predates the rule this plan needs"
                    >
                      n/a
                    </span>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.panel>
      </div>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :plans, :list, required: true
  attr :stats, :map, required: true

  defp stats_table(assigns) do
    ~H"""
    <.subsection id={@id} title={@title}>
      <div class="overflow-x-auto">
        <table class="w-full text-xs">
          <thead class="text-[11px] uppercase tracking-wide text-base-content/50">
            <tr class="border-b border-base-300">
              <th class="text-left py-1 pr-3">Plan</th>
              <th class="text-left py-1 pr-3">Switches on</th>
              <th class="text-right py-1 pr-3">Sessions</th>
              <th class="text-right py-1 pr-3">Total</th>
              <th class="text-right py-1 pr-3">Per session</th>
              <th class="text-right py-1 pr-3">Sessions up</th>
              <th class="text-right py-1 pr-3">Best</th>
              <th class="text-right py-1">Worst</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={p <- @plans}
              id={"#{@id}-#{key_id(p.key)}"}
              class={["border-b border-base-300/60", best?(@stats, p.key) && "bg-success/5"]}
            >
              <td class="py-1.5 pr-3 whitespace-nowrap">
                {p.name}
                <.tag :if={best?(@stats, p.key)} color="info">best total</.tag>
              </td>
              <td class="py-1.5 pr-3 text-[11px] text-base-content/60">{p.rule}</td>
              <td class="py-1.5 pr-3 text-right font-data">{@stats[p.key].sessions}</td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={@stats[p.key].total} format={:usd2} />
              </td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={@stats[p.key].per_session} format={:usd2} />
              </td>
              <td class="py-1.5 pr-3 text-right font-data">
                {if @stats[p.key].sessions > 0,
                  do: "#{@stats[p.key].wins} of #{@stats[p.key].sessions}",
                  else: "—"}
              </td>
              <td class="py-1.5 pr-3 text-right">
                <.signed value={@stats[p.key].best} format={:usd2} />
              </td>
              <td class="py-1.5 text-right">
                <.signed value={@stats[p.key].worst} format={:usd2} />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </.subsection>
    """
  end

  attr :plans, :list, required: true
  attr :by_regime, :map, required: true
  attr :all, :map, required: true
  attr :current, :string, default: nil

  # Plans down, regimes across (like trading_live's expectancy by regime).
  defp regime_matrix(assigns) do
    assigns = assign(assigns, cells: Performance.regimes())

    ~H"""
    <div class="overflow-x-auto">
      <table class="font-data text-[11px] w-full" id="perf-regimes">
        <thead>
          <tr class="text-base-content/50 uppercase tracking-wide">
            <th class="text-left pr-3 py-1" rowspan="2">Plan</th>
            <th
              :for={vol <- ~w(calm normal stressed)}
              colspan="3"
              class="text-center border-l border-base-300"
            >
              {vol}
            </th>
            <th class="text-center border-l border-base-300" rowspan="2">overall</th>
          </tr>
          <tr class="text-base-content/50 uppercase tracking-wide">
            <th
              :for={cell <- @cells}
              id={"perf-regime-head-#{String.replace(cell, "|", "-")}"}
              class={[
                "text-center px-1",
                String.ends_with?(cell, "|up") && "border-l border-base-300",
                cell == @current && "bg-primary/20 text-primary"
              ]}
              title={if cell == @current, do: "today's label", else: cell}
            >
              {cell |> String.split("|") |> List.last()}
            </th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={p <- @plans}
            id={"perf-regime-row-#{key_id(p.key)}"}
            class="border-t border-base-300/50"
          >
            <td class="pr-3 py-1 whitespace-nowrap font-sans text-xs">{p.name}</td>
            <td
              :for={cell <- @cells}
              class={[
                "text-center px-1 py-1 tabular-nums",
                String.ends_with?(cell, "|up") && "border-l border-base-300",
                cell == @current && "border-x border-primary/30"
              ]}
            >
              <.regime_cell stats={@by_regime[cell] && @by_regime[cell][p.key]} />
            </td>
            <td class="text-center px-1 py-1 tabular-nums border-l border-base-300">
              <.regime_cell stats={@all[p.key]} />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :stats, :map, default: nil

  defp regime_cell(%{stats: %{sessions: n}} = assigns) when n > 0 do
    ~H"""
    <span title={"total #{TradingPortfolio.Format.usd2(@stats.total)} · #{@stats.wins} of #{@stats.sessions} sessions up"}>
      <.signed value={@stats.per_session} format={:usd2} />
      <span class="text-base-content/40">({@stats.sessions})</span>
    </span>
    """
  end

  defp regime_cell(assigns) do
    ~H"""
    <span class="text-base-content/30">·</span>
    """
  end

  defp current_regime do
    case Snapshots.latest() do
      %{regime_label: label} -> label
      _ -> nil
    end
  end

  defp key_id({:variant, k}), do: "variant-#{k}"
  defp key_id(k), do: to_string(k)

  # The highest total (ties all marked), among plans scored on the most
  # sessions, so a plan that skipped older sessions can't lead on fewer.
  defp best?(stats, key) do
    max_n = stats |> Map.values() |> Enum.map(& &1.sessions) |> Enum.max(fn -> 0 end)
    full = for {_, s} <- stats, s.sessions == max_n, do: s.total

    max_n > 0 and stats[key].sessions == max_n and stats[key].total == Enum.max(full)
  end
end
