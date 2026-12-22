defmodule TradingPortfolio.MCP.Server do
  @moduledoc """
  MCP server at `/mcp`, same architecture as trading_pairs' and
  trading_live's: Anubis streamable-HTTP transport on the Phoenix
  endpoint, Bearer tokens from `TradingPortfolio.ApiTokens` checked by
  `TradingPortfolio.MCP.TokenValidator`.

  **Every tool is a read** and requires `mcp:read`; there is no
  `mcp:write` scope to grant. `TradingPortfolio.ReadOnlyTest` fails the
  build if a component registered here declares any other scope or has a
  write-like name.

  ## Tools

    * `get_rules` — the eligibility rules, version and fingerprint
    * `get_source_health` — the latest snapshot's per-source status
    * `get_plan` — the plan for a regime label (default: the snapshot's
      label), built from the latest stored snapshot

  ## Connecting a client

      mix portfolio.token "claude code"   # prints a read-only token once
      claude mcp add --transport http trading-portfolio http://localhost:4011/mcp \\
        --header "Authorization: Bearer <token>"
  """

  @mcp_resource_url (
                      host = System.get_env("PHX_HOST") || "localhost"
                      scheme = if host == "localhost", do: "http", else: "https"
                      "#{scheme}://#{host}/mcp"
                    )

  use Anubis.Server,
    name: "trading_portfolio",
    version: "1.0.0",
    capabilities: [:tools],
    authorization: [
      authorization_servers: [@mcp_resource_url],
      resource: @mcp_resource_url,
      realm: "trading_portfolio",
      scopes_supported: ["mcp:read"],
      validator: {TradingPortfolio.MCP.TokenValidator, []}
    ]

  component(TradingPortfolio.MCP.Tools.GetRules)
  component(TradingPortfolio.MCP.Tools.GetSourceHealth)
  component(TradingPortfolio.MCP.Tools.GetPlan)
  component(TradingPortfolio.MCP.Tools.GetCapitalPlan)
  component(TradingPortfolio.MCP.Tools.GetTrackRecord)

  @impl true
  def init(_client_info, frame), do: {:ok, frame}
end
