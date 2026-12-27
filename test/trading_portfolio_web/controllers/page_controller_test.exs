defmodule TradingPortfolioWeb.PageControllerTest do
  use TradingPortfolioWeb.ConnCase

  test "GET /rules shows the rules and the advisory chip", %{conn: conn} do
    html = conn |> get(~p"/rules") |> html_response(200)
    assert html =~ "Advisory · read-only"
    assert html =~ TradingPortfolio.Rules.version()
    assert html =~ ~s(data-theme="dark_pool")
  end

  test "GET /rules says blend, not shrink, and explains every rule", %{conn: conn} do
    html = conn |> get(~p"/rules") |> html_response(200)
    assert html =~ "blend_prior_sessions"
    refute html =~ ~r/shrink(?!-0)/
    assert html =~ "The overall mean counts as this many sessions"
    assert html =~ "quarantine, promoted"
    assert html =~ "consider pausing"
  end
end
