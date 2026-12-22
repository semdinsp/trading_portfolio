defmodule TradingPortfolio.Capital.Sizing do
  @moduledoc """
  Size one strategy at a capital, in whole shares or contracts, from
  trading_live's limits (fractions of equity, applied at the simulated
  capital). Pure.

  1. Units = the fewest allowed by any per-position limit: risk per trade
     (on dollars at risk), gross notional, and the strategy's bucket caps.
  2. If one unit breaks a limit, it doesn't fit: the result names the
     blocking limit and the smallest capital at which one unit fits.
  3. Never more than 5x the largest size actually traded; above the
     largest traded size the fill is marked "fills untested".
  """

  alias TradingPortfolio.Capital.Profile

  @max_multiple_of_traded 5

  @type limits :: map()

  @doc """
  `{:ok, size}` or `{:no_fit, %{limit, min_capital}}`.
  """
  def size(%Profile{} = p, capital, limits) do
    caps = caps(p, limits)

    units_by_limit =
      for {name, unit_value, pct} <- caps, do: {name, floor_units(pct * capital, unit_value)}

    traded_cap = round(p.max_traded_units * @max_multiple_of_traded)
    units = Enum.min([traded_cap | Enum.map(units_by_limit, &elem(&1, 1))])

    if units < 1 do
      {limit, min_capital} = min_capital(caps, 1)
      {:no_fit, %{limit: limit, min_capital: min_capital}}
    else
      {:ok,
       %{
         units: units,
         risk: units * p.unit_risk,
         notional: units * p.unit_notional,
         fills_untested: units > p.max_traded_units,
         at_traded_cap: units == traded_cap,
         # Capital at which one more unit would fit (nil at the 5x cap).
         next_unit_capital: if(units < traded_cap, do: elem(min_capital(caps, units + 1), 1))
       }}
    end
  end

  @doc """
  Per-position caps as `{limit, dollars per unit, fraction of capital}`.
  Missing percentages are skipped, never treated as zero.
  """
  def caps(%Profile{} = p, limits) do
    bucket = Enum.find(limits[:buckets] || [], &(&1.name == p.bucket)) || %{}

    [
      {:risk_per_trade, p.unit_risk, limits[:risk_per_trade]},
      {:max_open_risk, p.unit_risk, limits[:max_open_risk]},
      {:max_gross_notional, p.unit_notional, limits[:max_gross_notional]},
      {{:bucket_open_risk, p.bucket}, p.unit_risk, bucket[:max_open_risk]},
      {{:bucket_gross_notional, p.bucket}, p.unit_notional, bucket[:max_gross_notional]}
    ]
    |> Enum.filter(fn {_, v, pct} -> is_number(v) and v > 0 and is_number(pct) and pct > 0 end)
  end

  # The capital at which `units` fit every cap, and the cap that binds.
  defp min_capital([], _units), do: {nil, nil}

  defp min_capital(caps, units) do
    caps
    |> Enum.map(fn {name, v, pct} -> {name, Float.round(units * v / pct, 2)} end)
    |> Enum.max_by(&elem(&1, 1))
  end

  # A tiny epsilon so 300.0 / (0.003 * 100_000) isn't floored to 0 by float error.
  defp floor_units(budget, unit_value), do: trunc(Float.floor(budget / unit_value + 1.0e-9))
end
