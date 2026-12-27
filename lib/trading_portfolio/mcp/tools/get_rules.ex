defmodule TradingPortfolio.MCP.Tools.GetRules do
  @moduledoc """
  The eligibility rules in force: version, fingerprint, every threshold
  with a plain-language description, and the action table (live/paper × level). Requires `mcp:read`.
  """
  use Anubis.Server.Component, type: :tool, scopes: ["mcp:read"]

  alias TradingPortfolio.MCP.Tool
  alias TradingPortfolio.Rules

  schema do
  end

  @impl true
  def execute(_params, frame) do
    Tool.reply(frame, "get_rules", fn ->
      levels = [:strong, :leaning, :thin, :negative]

      {:ok,
       %{
         version: Rules.version(),
         fingerprint: Rules.fingerprint(),
         params: Rules.params(),
         descriptions: Rules.descriptions(),
         actions: %{
           live_now: Map.new(levels, &{&1, Rules.action(:live, &1)}),
           on_paper: Map.new(levels, &{&1, Rules.action(:paper, &1)})
         }
       }}
    end)
  end
end
