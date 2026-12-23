defmodule TradingPortfolio.MCP.Tools.GetTrackRecord do
  @moduledoc """
  Is following the plan worth it? The verdict ("unproven" until 20 counted
  sessions with following the plan ahead of all three), totals for
  following the plan, actually live, everything eligible switched on
  equally, and nothing on, each session's stored result, and today's
  provisional result. Every trade counts at the same dollars at risk.
  Reads stored results only; writes nothing. Requires `mcp:read`.
  """
  use Anubis.Server.Component, type: :tool, scopes: ["mcp:read"]

  alias TradingPortfolio.MCP.Tool
  alias TradingPortfolio.TrackRecord

  schema do
    field :sessions, :integer, description: "How many recent sessions to list (default 20)."
  end

  @impl true
  def execute(params, frame) do
    Tool.reply(frame, "get_track_record", fn ->
      rec = TrackRecord.record()
      s = rec.summary
      n = params[:sessions] || 20

      {:ok,
       %{
         status: s.status,
         reasons: s.reasons,
         sessions_counted: s.sessions,
         sessions_needed: s.needed,
         sessions_not_counted: s.not_counted,
         measure:
           "dollars with every trade at the same dollars at risk (Now capital x " <>
             "trading_live's risk-per-trade limit): compares which strategies were on, not size",
         totals_usd: s.totals,
         per_session_usd: s.per_session,
         worst_plan_session_usd: s.worst_plan_session,
         ahead: s.ahead,
         sessions:
           for r <- Enum.take(rec.results, max(n, 0)) do
             %{
               session_date: r.session_date,
               planned_for: rec.labels[r.session_date],
               counted: r.counted,
               plan_usd: r.plan_usd,
               actual_usd: r.actual_usd,
               equal_usd: r.equal_usd,
               plan_at_size_usd: r.plan_at_size_usd,
               actual_at_size_usd: r.actual_at_size_usd,
               target_usd: r.target_usd,
               trades: r.trades,
               strategies: r.strategies,
               notes: r.notes
             }
           end,
         provisional_today:
           rec.provisional &&
             Map.take(rec.provisional, [
               :session_date,
               :plan_usd,
               :actual_usd,
               :equal_usd,
               :trades,
               :notes,
               :measured_at
             ]),
         plan_stored_today: not is_nil(rec.stored_today),
         plan_variants: %{
           measure:
             "each variant is a set of the strategies running at 08:45, scored like actually live; " <>
               "ranked over the sessions every variant can be scored on",
           sessions: rec.variants.sessions,
           sessions_skipped: rec.variants.skipped,
           leader: rec.variants.leader,
           rows:
             Enum.map(
               rec.variants.rows,
               &Map.take(&1, [:key, :name, :rule, :sessions, :total, :per_session, :worst])
             ),
           today_provisional: rec.variants_today
         }
       }}
    end)
  end
end
