defmodule Mix.Tasks.Portfolio.Token do
  @shortdoc "Create a read-only token for this app's /mcp (printed once)"
  @moduledoc """
  Creates a token for trading_portfolio's own MCP server and JSON API.
  The only scopes that exist are read scopes, so every token is read-only.

      mix portfolio.token "claude code"
      mix portfolio.token "claude code" --days 90
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, [label | _], _} = OptionParser.parse(args, strict: [days: :integer])
    Mix.Task.run("app.start")

    {:ok, raw, token} =
      TradingPortfolio.ApiTokens.create(%{
        label: label,
        scopes: TradingPortfolio.ApiTokens.ApiToken.scopes(),
        expires_in_days: opts[:days]
      })

    Mix.shell().info("token #{token.id} (#{Enum.join(token.scopes, ", ")}):\n\n  #{raw}\n")
  end
end
