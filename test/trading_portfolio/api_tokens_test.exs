defmodule TradingPortfolio.ApiTokensTest do
  use TradingPortfolio.DataCase, async: true

  alias TradingPortfolio.ApiTokens

  test "an invalid expiry is rejected, never turned into a permanent token" do
    for days <- [0, -3, "abc", "1.5"] do
      assert {:error, %Ecto.Changeset{}} =
               ApiTokens.create(%{label: "x", scopes: ["mcp:read"], expires_in_days: days})
    end
  end

  test "a valid expiry is set" do
    {:ok, _raw, token} = ApiTokens.create(%{label: "x", scopes: ["mcp:read"], expires_in_days: 7})
    assert DateTime.diff(token.expires_at, DateTime.utc_now(), :day) in 6..7
  end

  describe "verify/1" do
    test "a live token verifies; a wrong, revoked or expired one never does" do
      {:ok, raw, token} = ApiTokens.create(%{label: "x", scopes: ["mcp:read"]})
      assert {:ok, %{id: id}} = ApiTokens.verify(raw)
      assert id == token.id

      assert ApiTokens.verify(raw <> "x") == :error
      assert ApiTokens.verify(nil) == :error

      {:ok, _} = ApiTokens.revoke(token)
      assert ApiTokens.verify(raw) == :error
    end

    test "an expired token is refused" do
      {:ok, raw, token} =
        ApiTokens.create(%{label: "x", scopes: ["mcp:read"], expires_in_days: 1})

      token
      |> Ecto.Changeset.change(
        expires_at: DateTime.add(DateTime.utc_now(), -60) |> DateTime.truncate(:second)
      )
      |> TradingPortfolio.Repo.update!()

      assert ApiTokens.verify(raw) == :error
    end
  end
end
