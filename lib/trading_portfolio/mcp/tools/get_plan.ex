defmodule TradingPortfolio.MCP.Tools.GetPlan do
  @moduledoc """
  The plan for one regime label, built from the latest stored snapshot:
  what is live now (keep / consider pausing), paper candidates and watch
  items, sources that were down, and the screening summary. Evidence is
  by entry regime only, simulated from past results. Requires `mcp:read`.
  """
  use Anubis.Server.Component, type: :tool, scopes: ["mcp:read"]

  alias TradingPortfolio.MCP.Tool
  alias TradingPortfolio.{Plan, PlanJSON, Snapshots}

  schema do
    field :regime, {:enum, TradingPortfolio.Plan.labels()},
      description: "Regime label, e.g. normal|up. Defaults to the snapshot's label."
  end

  @impl true
  def execute(params, frame) do
    Tool.reply(frame, "get_plan", fn ->
      case Snapshots.latest() do
        nil ->
          {:error, "no snapshot yet"}

        run ->
          case params[:regime] || run.regime_label do
            nil ->
              {:error, "no regime label in the snapshot; pass regime"}

            regime ->
              plan = run |> Snapshots.sources() |> Plan.build(regime, now: run.taken_at)
              {:ok, Map.put(PlanJSON.render(plan), :snapshot_run_id, run.id)}
          end
      end
    end)
  end
end
