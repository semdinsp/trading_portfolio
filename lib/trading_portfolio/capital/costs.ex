defmodule TradingPortfolio.Capital.Costs do
  @moduledoc """
  Round-trip IBKR costs at a simulated size, from `TradingCore.Costs.IBKR`
  (fixed plan). Fixed minimums weigh less on larger trades, so net E(R)
  can improve with size. Pure; returns dollars as a float.
  """

  alias TradingCore.Costs.IBKR

  @doc "Buy plus sell cost for `units` of a profile's instrument."
  @spec round_trip(:stock | :option, pos_integer(), float()) :: float()
  def round_trip(_asset, units, _unit_notional) when units < 1, do: 0.0

  def round_trip(:stock, units, unit_notional) do
    {u, value} = {dec(units), dec(units * unit_notional)}
    IBKR.order_cost(u, value, :buy) |> Decimal.add(IBKR.order_cost(u, value, :sell)) |> to_f()
  end

  def round_trip(:option, units, unit_notional) do
    {u, value} = {dec(units), dec(units * unit_notional)}
    IBKR.option_cost(u, value, :buy) |> Decimal.add(IBKR.option_cost(u, value, :sell)) |> to_f()
  end

  defp dec(x) when is_integer(x), do: Decimal.new(x)
  defp dec(x), do: Decimal.from_float(x * 1.0)
  defp to_f(d), do: Decimal.to_float(d)
end
