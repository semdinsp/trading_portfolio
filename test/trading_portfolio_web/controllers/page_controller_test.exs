defmodule TradingPortfolioWeb.PageControllerTest do
  use TradingPortfolioWeb.ConnCase

  test "GET /rules shows the rules and the advisory chip", %{conn: conn} do
    html = conn |> get(~p"/rules") |> html_response(200)
    assert html =~ "Advisory · read-only"
    assert html =~ TradingPortfolio.Rules.version()
    assert html =~ ~s(data-theme="dark_pool")
  end
end
