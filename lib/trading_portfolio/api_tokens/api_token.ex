defmodule TradingPortfolio.ApiTokens.ApiToken do
  @moduledoc """
  A scoped, revocable Bearer token for the MCP server (`/mcp`,
  `TradingPortfolio.MCP.TokenValidator`), and later a JSON API (not built
  yet). Same convention as
  `trading_live`'s `ApiToken`: 32 random bytes, URL-safe base64, shown
  once at creation; only the SHA-256 hash is stored.

  A token isn't "an API token" or "an MCP token" by type, only by the
  scopes it carries:

    * `api:read` — reserved for the planned JSON API (GET only); unlocks
      nothing today
    * `mcp:read` — the MCP server's tools (all of them read)

  There is deliberately **no write scope**: this app is advisory and has
  no write tool or write route for a scope to unlock.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  @scopes ~w(api:read mcp:read)
  @rand_size 32

  schema "api_tokens" do
    field :label, :string
    field :token_hash, :binary, redact: true
    field :scopes, {:array, :string}, default: []
    field :expires_at, :utc_datetime
    field :revoked_at, :utc_datetime
    field :last_used_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def scopes, do: @scopes

  @doc "A fresh raw token and its hash. The raw token is never stored."
  @spec generate() :: {String.t(), binary()}
  def generate do
    raw = :crypto.strong_rand_bytes(@rand_size) |> Base.url_encode64(padding: false)
    {raw, hash(raw)}
  end

  @doc "SHA-256 of a raw token (of its decoded bytes when it is valid base64)."
  def hash(raw) when is_binary(raw) do
    case Base.url_decode64(raw, padding: false) do
      {:ok, bytes} -> :crypto.hash(:sha256, bytes)
      :error -> :crypto.hash(:sha256, raw)
    end
  end

  @doc false
  def create_changeset(token, attrs) do
    token
    |> cast(attrs, [:label, :token_hash, :scopes, :expires_at])
    |> update_change(:label, &String.trim/1)
    |> validate_required([:label, :token_hash])
    |> validate_length(:label, max: 80)
    |> validate_subset(:scopes, @scopes)
    |> validate_some_scope()
    |> unique_constraint(:token_hash)
    |> then(fn cs ->
      if attrs["invalid_expiry"],
        do: add_error(cs, :expires_at, "expiry must be a whole number of days above 0"),
        else: cs
    end)
  end

  # Not validate_length: an empty list equals the schema default, so it
  # isn't a "change" and validate_length would skip it.
  defp validate_some_scope(changeset) do
    case get_field(changeset, :scopes) do
      [_ | _] -> changeset
      _ -> add_error(changeset, :scopes, "pick at least one scope")
    end
  end

  def active?(%__MODULE__{revoked_at: nil, expires_at: nil}), do: true

  def active?(%__MODULE__{revoked_at: nil, expires_at: exp}),
    do: DateTime.compare(exp, DateTime.utc_now()) == :gt

  def active?(_), do: false
end
