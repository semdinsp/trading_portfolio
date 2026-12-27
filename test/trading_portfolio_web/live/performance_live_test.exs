defmodule TradingPortfolioWeb.PerformanceLiveTest do
  use TradingPortfolioWeb.ConnCase

  import Phoenix.LiveViewTest

  test "shows both windows and the empty sessions note with no results", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/performance")

    assert html =~ "Performance by plan"
    assert has_element?(view, "#perf-last-30")
    assert has_element?(view, "#perf-all-time")
    assert has_element?(view, "#perf-all-time-plan")
    assert has_element?(view, "#perf-all-time-variant-strong_today")
    assert has_element?(view, "#perf-empty")
    assert has_element?(view, "#perf-regimes #perf-regime-head-stressed-down")
    assert has_element?(view, "#perf-regime-row-variant-strong_today")
    assert html =~ ~s(href="/performance")
  end
end
