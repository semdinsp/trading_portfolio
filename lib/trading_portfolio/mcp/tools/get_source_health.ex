defmodule TradingPortfolio.MCP.Tools.GetSourceHealth do
  @moduledoc """
  The latest snapshot run and each source's status (`ok` or `down` with
  the error). Requires `mcp:read`.
  """
  use Anubis.Server.Component, type: :tool, scopes: ["mcp:read"]

  alias TradingPortfolio.MCP.Tool
  alias TradingPortfolio.Snapshots

  schema do
  end

  @impl true
  def execute(_params, frame) do
    Tool.reply(frame, "get_source_health", fn ->
      case Snapshots.latest_run() do
        nil ->
          {:error, "no snapshot yet"}

        run ->
          {:ok,
           %{
             run_id: run.id,
             taken_at: run.taken_at,
             kind: run.kind,
             regime_label: run.regime_label,
             regime_session_date: run.regime_session_date,
             rules_version: run.rules_version,
             sources: run.sources
           }}
      end
    end)
  end
end
