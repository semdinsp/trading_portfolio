defmodule TradingPortfolio.Format do
  @moduledoc """
  Number and time formatting shared by the page, alerts, the track record
  and the mix tasks. Pure; `nil` reads as an em dash.
  """

  @doc "Whole US dollars with thousands separators: $12,000, -$350."
  def usd(nil), do: "—"
  def usd(x) when is_number(x), do: sign(x) <> "$" <> commas(abs(round(x)))

  @doc "US dollars to the cent: $8.12."
  def usd2(nil), do: "—"

  def usd2(x) when is_number(x) do
    cents = round(abs(x) * 100)
    sign(x) <> "$" <> commas(div(cents, 100)) <> "." <> pad2(rem(cents, 100))
  end

  @doc "US dollars to the cent with an explicit sign: +$8.12, -$8.12."
  def signed_usd2(x) when is_number(x) and x < 0, do: usd2(x)
  def signed_usd2(x) when is_number(x), do: "+" <> usd2(x)

  @doc "An R value to 3 places."
  def r(nil), do: "—"
  def r(x) when is_number(x), do: :erlang.float_to_binary(x * 1.0, decimals: 3)

  @doc "A fraction as a percent: 0.003 -> 0.3%."
  def pct(nil), do: "—"
  def pct(x) when is_number(x), do: trim(:erlang.float_to_binary(x * 100.0, decimals: 3)) <> "%"

  @doc "A time in New York: 2026-12-22 08:45 ET."
  def ny_time(nil), do: "—"

  def ny_time(%DateTime{} = dt),
    do: dt |> TradingPortfolio.Market.ny() |> Calendar.strftime("%Y-%m-%d %H:%M ET")

  @doc "An integer with thousands separators."
  def commas(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp sign(x) when x < 0, do: "-"
  defp sign(_), do: ""

  defp pad2(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  defp trim(s), do: s |> String.trim_trailing("0") |> String.trim_trailing(".")
end
