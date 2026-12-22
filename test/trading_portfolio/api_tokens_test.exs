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
end
