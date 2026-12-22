defmodule TradingPortfolio.Sources do
  @moduledoc """
  Where each source app lives. Every base URL and token comes from config
  (`config/runtime.exs`, env vars `<APP>_API_URL`, `<APP>_MCP_URL`,
  `<APP>_API_TOKEN`, `<APP>_MCP_TOKEN`). trading_system, trading_pairs and
  trading_risk run on the old Mac mini behind an SSH tunnel on localhost;
  a dropped tunnel is just an unreachable URL, reported as "source down".
  """

  @apps [
    :trading_system,
    :trading_options_sim,
    :trading_pairs,
    :trading_live,
    :trading_signal,
    :trading_risk
  ]

  def apps, do: @apps

  @doc "Merged config for one source app: `api_url`, `mcp_url`, `api_token`, `mcp_token`."
  def config(app) when app in @apps do
    :trading_portfolio |> Application.get_env(:sources, []) |> Keyword.get(app, [])
  end

  def timeout, do: Application.get_env(:trading_portfolio, :sources_timeout_ms, 15_000)
end
