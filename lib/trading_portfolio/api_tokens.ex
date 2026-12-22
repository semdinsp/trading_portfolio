defmodule TradingPortfolio.ApiTokens do
  @moduledoc """
  Access tokens for the MCP server (see `TradingPortfolio.ApiTokens.ApiToken`).
  Created with the `mix portfolio.token` task and verified by
  `TradingPortfolio.MCP.TokenValidator`. There is no revoke command yet:
  `revoke/1` is the only way (from an RPC eval), until the settings page.

  Revoking keeps the row (with `revoked_at`) so the list of what existed,
  who made it and when it was last used stays auditable.
  """
  import Ecto.Query

  alias TradingPortfolio.ApiTokens.ApiToken
  alias TradingPortfolio.Repo

  # last_used_at is a "roughly when" for the settings page, not an audit
  # log: write it at most once a minute per token, not on every request.
  @touch_every_s 60

  @doc "Active (not revoked, not expired) tokens, newest first."
  def list_active do
    now = DateTime.utc_now()

    ApiToken
    |> where([t], is_nil(t.revoked_at))
    |> where([t], is_nil(t.expires_at) or t.expires_at > ^now)
    |> order_by([t], desc: t.inserted_at)
    |> Repo.all()
  end

  @doc """
  Create a token. `attrs`: `label`, `scopes`, optional `expires_in_days`
  (positive integer) Returns `{:ok, raw_token, token}` —
  the only time the raw token exists.
  """
  def create(attrs) do
    {raw, hash} = ApiToken.generate()

    attrs =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("token_hash", hash)
      |> put_expiry()

    case %ApiToken{} |> ApiToken.create_changeset(attrs) |> Repo.insert() do
      {:ok, token} -> {:ok, raw, token}
      error -> error
    end
  end

  defp put_expiry(%{"expires_in_days" => days} = attrs) when days not in [nil, ""] do
    case Integer.parse(to_string(days)) do
      {n, ""} when n > 0 ->
        expires = DateTime.utc_now() |> DateTime.add(n * 86_400) |> DateTime.truncate(:second)
        Map.put(attrs, "expires_at", expires)

      _ ->
        # Fail closed: a bad expiry must never become a permanent token.
        Map.put(attrs, "invalid_expiry", true)
    end
  end

  defp put_expiry(attrs), do: attrs

  def revoke(%ApiToken{} = token) do
    token
    |> Ecto.Changeset.change(revoked_at: DateTime.utc_now() |> DateTime.truncate(:second))
    |> Repo.update()
  end

  def get(id), do: Repo.get(ApiToken, id)

  @doc """
  The active token for a raw Bearer string, or `:error`. Records
  `last_used_at` (throttled).
  """
  @spec verify(String.t()) :: {:ok, ApiToken.t()} | :error
  def verify(raw) when is_binary(raw) do
    now = DateTime.utc_now()

    ApiToken
    |> where([t], t.token_hash == ^ApiToken.hash(raw))
    |> where([t], is_nil(t.revoked_at))
    |> where([t], is_nil(t.expires_at) or t.expires_at > ^now)
    |> Repo.one()
    |> case do
      nil -> :error
      token -> {:ok, touch(token, now)}
    end
  end

  def verify(_), do: :error

  defp touch(%ApiToken{last_used_at: last} = token, now) do
    if is_nil(last) or DateTime.diff(now, last) >= @touch_every_s do
      at = DateTime.truncate(now, :second)

      from(t in ApiToken, where: t.id == ^token.id)
      |> Repo.update_all(set: [last_used_at: at])

      %{token | last_used_at: at}
    else
      token
    end
  end

  def has_scope?(%ApiToken{scopes: scopes}, scope), do: scope in scopes
end
