defmodule TradingPortfolio.PlanJSON do
  @moduledoc """
  A plan as plain JSON-ready maps, shared by the MCP tools and the
  `portfolio.snapshot` task. Every row carries its full `version_id` and
  source app. E(R) stays in its own app's units (`r_unit`).
  """

  alias TradingPortfolio.Evidence.Eligibility.Cell

  def render(plan) do
    %{
      label: "simulated from past results",
      regime: plan.regime,
      regime_session_date: plan.regime_session_date,
      # "all" = real + simulated trading_live fills; "real" = broker fills only.
      live_fills: plan.live_fills,
      rules_version: plan.rules_version,
      rules_fingerprint: plan.rules_fingerprint,
      built_at: plan.built_at,
      source_health: plan.health,
      sources_down: for(h <- plan.health, h.status != :ok, do: h.app),
      warnings: plan.warnings,
      # nil (not []) when trading_live is down: unknown, not "nothing live".
      live_now:
        plan.live &&
          for r <- plan.live, r.record.live? do
            %{
              app: :trading_live,
              version_id: r.record.version_id,
              name: r.record.name,
              # :live = real money, :simulated = simulated fills; both count as running.
              mode: r.record[:mode],
              source_app: r.record.source_app,
              source_version_id: r.record.source_version_id,
              # Three views, never pooled: R units differ across apps, so
              # "combined" is the decision from both records, not a merged mean.
              paper: cell(r.paper_cell),
              paper_missing: r.paper_missing,
              live: cell(r.live_cell),
              combined: %{
                level: r.level,
                action: r.action,
                diverging: r.diverging?,
                rule:
                  "paper until live has the sample floor, then the more cautious of the two; " <>
                    "a sign conflict caps at Thin; paper + / live - is never keep"
              },
              level: r.level,
              action: r.action,
              # trading_live runs every strategy in every regime; this says
              # whether today's label is one its evidence supports.
              regime_fit: r.fit,
              meant_for: r.meant_for,
              today: %{
                session_date: plan.session_date,
                closes: r.today.closes,
                r: round4(r.today.r),
                pnl_net: round4(r.today.pnl_net),
                by_fill:
                  Map.new(r.today_by_fill, fn {k, t} ->
                    {k, %{closes: t.closes, r: round4(t.r), pnl_net: round4(t.pnl_net)}}
                  end)
              },
              notes: r.notes
            }
          end,
      suggested_changes:
        plan.changes &&
          for r <- plan.changes do
            %{version_id: r.record.version_id, name: r.record.name, action: r.action}
          end,
      paper_candidates:
        for r <- plan.candidates do
          %{
            app: r.record.app,
            version_id: r.record.version_id,
            name: r.record.name,
            stage: r.record.stage,
            level: r.level,
            action: r.action,
            evidence: cell(r.cell)
          }
        end,
      paper_not_listed: plan.not_listed,
      screening: plan.screening
    }
  end

  defp cell(nil), do: nil

  defp cell(%Cell{} = c) do
    %{
      app: c.app,
      version_id: c.version_id,
      regime: c.regime,
      r_unit: c.r_unit,
      basis: c.basis,
      level: c.level,
      closes: c.closes,
      sessions: c.sessions,
      regime_mean_r: round4(c.regime_mean),
      blended_mean_r: round4(c.blended_mean),
      lcb95_adjusted: round4(c.lcb95_adjusted),
      overall_mean_r: round4(c.overall_mean),
      fragile: c.fragile?,
      reasons: c.reasons
    }
  end

  defp round4(x) when is_float(x), do: Float.round(x, 4)
  defp round4(x), do: x
end
