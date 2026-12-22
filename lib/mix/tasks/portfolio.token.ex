defmodule Mix.Tasks.Portfolio.Token do
  @shortdoc "Create a read-only token for this app's /mcp (printed once)"
  @moduledoc """
  Creates a token for trading_portfolio's own MCP server.
  The only scopes that exist are read scopes, so every token is read-only.

      mix portfolio.token "claude code"
      mix portfolio.token "claude code" --days 90
  """
  use Mix.Task

  @impl true
  def run(args) do
    # parse! raises on an unknown flag or a non-integer --days, so a typo
    # can never silently produce a token without the intended expiry.
    {opts, args} = OptionParser.parse!(args, strict: [days: :integer])
    label = List.first(args) || Mix.raise("usage: mix portfolio.token LABEL [--days N]")
    Mix.Task.run("app.start")

    case TradingPortfolio.ApiTokens.create(%{
           label: label,
           scopes: TradingPortfolio.ApiTokens.ApiToken.scopes(),
           expires_in_days: opts[:days]
         }) do
      {:ok, raw, token} ->
        Mix.shell().info("token #{token.id} (#{Enum.join(token.scopes, ", ")}):\n\n  #{raw}\n")

      {:error, changeset} ->
        Mix.raise("token not created: #{inspect(changeset.errors)}")
    end
  end
end
