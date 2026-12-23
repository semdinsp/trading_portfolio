defmodule TradingPortfolio.MCP.Tools.GetCapitalPlan do
  @moduledoc """
  Which eligible strategies fit together, and at what size, from the
  latest stored snapshot: the set at Now and at Target (or one `capital`),
  what didn't fit and the capital it needs, the Now -> Target changes, and
  the table across presets. Eligibility comes from the plan and never
  changes with capital. Simulated from past results; writes nothing.
  Requires `mcp:read`.
  """
  use Anubis.Server.Component, type: :tool, scopes: ["mcp:read"]

  alias TradingPortfolio.{Capital, CapitalJSON, Plan, Snapshots}
  alias TradingPortfolio.MCP.Tool

  schema do
    field :regime, {:enum, TradingPortfolio.Plan.labels()},
      description: "Regime label. Defaults to the snapshot's label."

    field :levels, {:enum, ["strong", "exploratory"]},
      description: "'strong' (default) or 'exploratory' (Strong + Leaning)."

    field :live_fills, {:enum, ["all", "real"]},
      description: "trading_live evidence: 'all' (default) or 'real' broker fills only."

    field :capital, :integer,
      description: "One what-if capital in whole USD; omit for Now and Target."
  end

  @impl true
  def execute(params, frame) do
    Tool.reply(frame, "get_capital_plan", fn ->
      with run when not is_nil(run) <- Snapshots.latest() || {:error, "no snapshot yet"},
           regime when is_binary(regime) <-
             params[:regime] || run.regime_label ||
               {:error, "no regime label in the snapshot; pass regime"} do
        sources = Snapshots.sources(run)
        live_fills = if params[:live_fills] == "real", do: :real, else: :all
        levels = if params[:levels] == "exploratory", do: :exploratory, else: :strong
        plan = Plan.build(sources, regime, now: run.taken_at, live_fills: live_fills)
        view(sources, plan, run, levels, params[:capital])
      end
    end)
  end

  defp view(sources, plan, run, levels, capital) when is_number(capital) do
    with {:ok, v} <- Capital.build(sources, plan, capital * 1.0, levels: levels) do
      {:ok, %{snapshot_run_id: run.id, warnings: plan.warnings, view: CapitalJSON.render(v)}}
    end
  end

  defp view(sources, plan, run, levels, nil) do
    now = Capital.now_capital(sources)

    with {:ok, n} <- Capital.build(sources, plan, now.value, levels: levels),
         {:ok, t} <- Capital.build(sources, plan, Capital.target_capital(), levels: levels),
         {:ok, table} <- Capital.preset_table(sources, plan, levels: levels) do
      {:ok,
       %{
         snapshot_run_id: run.id,
         warnings: plan.warnings ++ now.warnings,
         now:
           Map.merge(CapitalJSON.render(n), %{capital_source: now.source, capital_note: now.note}),
         target: CapitalJSON.render(t),
         now_to_target: CapitalJSON.compare(Capital.compare(n, t)),
         presets: table
       }}
    end
  end
end
