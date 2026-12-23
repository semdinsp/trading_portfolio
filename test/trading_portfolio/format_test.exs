defmodule TradingPortfolio.FormatTest do
  use ExUnit.Case, async: true

  alias TradingPortfolio.{Format, Market}

  test "dollars" do
    assert Format.usd(12_000.4) == "$12,000"
    assert Format.usd(-350) == "-$350"
    assert Format.usd2(1234.5) == "$1,234.50"
    assert Format.usd2(-0.05) == "-$0.05"
    assert Format.signed_usd2(8.1) == "+$8.10"
    assert Format.signed_usd2(-8.1) == "-$8.10"
    assert Format.usd(nil) == "—"
  end

  test "R and percent" do
    assert Format.r(0.4) == "0.400"
    assert Format.pct(0.003) == "0.3%"
    assert Format.pct(0.1) == "10%"
  end

  test "New York session time" do
    # 03:00 UTC on 23 Dec is still 22 Dec in New York.
    assert Market.session_date(~U[2026-12-23 03:00:00Z]) == ~D[2026-12-22]
    assert Format.ny_time(~U[2026-12-22 13:45:00Z]) == "2026-12-22 08:45 ET"
    {from, to} = Market.day_bounds(~D[2026-12-22])
    assert from == ~U[2026-12-22 05:00:00Z]
    assert DateTime.diff(to, from, :hour) == 24
  end
end
