defmodule TradingPortfolioWeb.PortfolioLive.TrackRecordPanel do
  @moduledoc """
  The track record panel of the plan page.
  """
  use TradingPortfolioWeb, :html

  import TradingPortfolioWeb.PortfolioComponents

  attr :track, :any, required: true

  def track_record_panel(assigns) do
    ~H"""
    <.panel id="track-record" title="Track record" icon="hero-chart-bar">
      <:aside>
        <.tag :if={@track.summary.status == :beats_all} color="success">
          ahead of all three
        </.tag>
        <.tag :if={@track.summary.status == :unproven} color="warning">unproven</.tag>
      </:aside>
      <.track_record track={@track} />
    </.panel>
    """
  end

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
          {@b.sessions} of {TradingPortfolio.TrackRecord.sessions_needed()} sessions · same dollars at risk per trade · a leader means nothing before {TradingPortfolio.TrackRecord.sessions_needed()}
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
end
