defmodule TradingPortfolio.MCP.TokenValidator do
  @moduledoc """
  Adapts `TradingPortfolio.ApiTokens.verify/1` to
  `Anubis.Server.Authorization.Validator`, so the MCP server accepts the
  tokens `mix portfolio.token` creates (same pattern as `trading_live`'s
  `MCP.TokenValidator`).

  `"aud"` is set to the configured resource only because Anubis rejects a
  nil audience; tokens have no audience of their own. Expiry and
  revocation are already enforced by `verify/1`.
  """
  @behaviour Anubis.Server.Authorization.Validator

  require Logger

  alias TradingPortfolio.ApiTokens

  @impl true
  def validate_token(raw, config) do
    case ApiTokens.verify(raw) do
      {:ok, token} ->
        {:ok, %{"sub" => token.id, "scopes" => token.scopes, "aud" => config.resource}}

      :error ->
        Logger.warning("MCP auth: rejected token (invalid, expired, or revoked)")
        {:error, :invalid_token}
    end
  end
end
