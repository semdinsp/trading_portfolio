defmodule TradingPortfolio.MCP.Tools.GetPlan do
  @moduledoc """
  The plan for one regime label, built from the latest stored snapshot:
  what is live now (keep / consider pausing), paper candidates and watch
  items, sources that were down, and the screening summary. Evidence is
  by entry regime only, simulated from past results. Requires `mcp:read`.
  """
  use Anubis.Server.Component, type: :tool, scopes: ["mcp:read"]

  alias TradingPortfolio.MCP.Tool

  @stale_snapshot_hours 24
  alias TradingPortfolio.{Plan, PlanJSON, Snapshots}

  schema do
    field :regime, {:enum, TradingPortfolio.Plan.labels()},
      description: "Regime label, e.g. normal|up. Defaults to the snapshot's label."

    field :live_fills, {:enum, ["all", "real"]},
      description:
        "trading_live evidence: 'all' (default) = real and simulated fills; 'real' = broker fills only."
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
              plan =
                run
                |> Snapshots.sources()
                |> Plan.build(regime,
                  now: run.taken_at,
                  live_fills: if(params[:live_fills] == "real", do: :real, else: :all)
                )

              age_h = DateTime.diff(DateTime.utc_now(), run.taken_at, :hour)

              json =
                plan
                |> PlanJSON.render()
                |> Map.merge(%{snapshot_run_id: run.id, snapshot_taken_at: run.taken_at})
                |> Map.update!(:warnings, fn w ->
                  if age_h >= @stale_snapshot_hours,
                    do: w ++ ["snapshot is #{age_h} hours old; take a new one before acting"],
                    else: w
                end)

              {:ok, json}
          end
      end
    end)
  end
end
