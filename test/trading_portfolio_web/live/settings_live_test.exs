defmodule TradingPortfolioWeb.SettingsLiveTest do
  use TradingPortfolioWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias TradingPortfolio.ApiTokens

  test "generating a token copies it and shows it once; only its hash is stored", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/settings")
    assert html =~ "No active tokens"

    view |> form("#create-token-form", label: "claude-code", expiry: "30") |> render_submit()

    [_, raw] =
      Regex.run(~r/>\s*([A-Za-z0-9_-]+)\s*</, view |> element("#new-token-value") |> render())

    assert byte_size(raw) > 30
    assert_push_event(view, "copy-token", %{token: ^raw})

    assert {:ok, token} = ApiTokens.verify(raw)
    assert token.label == "claude-code"
    assert token.scopes == ["mcp:read"]
    assert token.expires_at
    refute token.token_hash == raw

    assert has_element?(view, "#tokens-table", "claude-code")

    # Dismissed: gone for good, and a fresh visit never shows it.
    view |> element("button", "I've saved it, hide it") |> render_click()
    refute has_element?(view, "#new-token")
    {:ok, _view, html} = live(conn, ~p"/settings")
    refute html =~ raw
  end

  test "a label is required", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings")
    html = view |> form("#create-token-form", label: "  ") |> render_submit()
    assert html =~ "Give the token a label"
    assert ApiTokens.list_active() == []
  end

  test "never expiring is allowed", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings")
    view |> form("#create-token-form", label: "desktop", expiry: "") |> render_submit()
    assert [%{expires_at: nil}] = ApiTokens.list_active()
  end

  test "revoking a token stops it working", %{conn: conn} do
    {:ok, raw, token} = ApiTokens.create(%{label: "old", scopes: ["mcp:read"]})
    {:ok, view, _} = live(conn, ~p"/settings")

    view |> element("#token-#{token.id} button", "Revoke") |> render_click()
    refute has_element?(view, "#token-#{token.id}")
    assert ApiTokens.verify(raw) == :error
  end

  test "the navbar links to settings", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ ~s(href="/settings")
  end
end
