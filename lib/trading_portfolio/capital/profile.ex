defmodule TradingPortfolio.Capital.Profile do
  @moduledoc """
  What the capital engine needs to size one eligible strategy, built from
  its real closed trades. Pure.

  Everything is in the strategy's own app and units: `blended_r` and
  `lcb_r` come from the same record's evidence cell, and `unit_risk`
  (dollars at risk per share or contract) is the R denominator of that
  same record, so `R x unit_risk` is dollars without comparing R across
  apps.

  A strategy that can't be sized (no trade-level data, no regime mean)
  is still a profile, with `unavailable` saying why, so it is listed
  instead of silently dropped.
  """

  alias TradingPortfolio.Evidence.Close
  alias TradingPortfolio.Evidence.Eligibility.Cell

  # Broad US index products move together: one family, so a SPY put and a
  # QQQ put are one short-market bet.
  @us_index ~w(SPY QQQ IWM DIA SPX SPXW XSP NDX RUT VOO IVV ES MES NQ MNQ RTY M2K YM MYM)

  defstruct [
    :app,
    :version_id,
    :name,
    :mode,
    :level,
    :r_unit,
    :asset,
    :symbol,
    :family,
    :side,
    :bucket,
    :multiplier,
    :unit_risk,
    :unit_notional,
    :max_traded_units,
    :blended_r,
    :lcb_r,
    :closes_per_session,
    :cost_hist_r,
    :unavailable,
    trades: []
  ]

  @type t :: %__MODULE__{}

  @doc """
  A trading_live strategy: `closes` are its `%Close{}`s (already limited
  to the chosen fill sample), `cell` its evidence in the regime, and
  `exposures` its `[%{symbol, bucket, side}]` from `get_allocation_state`.
  """
  @spec from_live(map(), [Close.t()], Cell.t(), [map()]) :: t()
  def from_live(record, closes, %Cell{} = cell, exposures) do
    base = base(record, cell)
    trades = closes |> Enum.filter(&sizable?/1) |> Enum.map(&trade/1)

    cond do
      trades == [] ->
        %{base | unavailable: "no closed trades with quantity, entry price and dollars at risk"}

      not is_number(cell.blended_mean) ->
        %{base | unavailable: "no regime mean for #{cell.regime}"}

      true ->
        {symbol, bucket, side} = exposure(exposures, trades)
        multiplier = median(Enum.map(trades, & &1.multiplier))

        %{
          base
          | asset: if(multiplier > 1, do: :option, else: :stock),
            symbol: symbol,
            family: family(symbol),
            side: side,
            bucket: bucket,
            multiplier: multiplier,
            unit_risk: median(Enum.map(trades, & &1.unit_risk)),
            unit_notional: median(Enum.map(trades, & &1.unit_notional)),
            max_traded_units: trades |> Enum.map(& &1.units) |> Enum.max(),
            blended_r: cell.blended_mean,
            lcb_r: cell.lcb95_adjusted,
            closes_per_session: closes_per_session(cell),
            cost_hist_r: cost_hist_r(trades),
            trades: trades
        }
    end
  end

  @doc "A strategy that can't be sized, with the reason."
  @spec unavailable(map(), Cell.t() | nil, String.t()) :: t()
  def unavailable(record, cell, reason), do: %{base(record, cell) | unavailable: reason}

  @doc "The symbol family used to group bets."
  def family(nil), do: nil

  def family(symbol) do
    root =
      case TradingContract.OccSymbol.parse(symbol) do
        {:ok, %{underlying: u}} -> u
        _ -> symbol |> String.split(~r/[\s:]/, trim: true) |> List.first()
      end

    root = String.upcase(root || symbol)
    if root in @us_index, do: "us_index", else: root
  end

  # --- helpers --------------------------------------------------------

  defp base(record, cell) do
    %__MODULE__{
      app: record.app,
      version_id: record.version_id,
      name: record[:name],
      mode: record[:mode],
      level: cell && cell.level,
      r_unit: (cell && cell.r_unit) || record[:r_unit]
    }
  end

  defp sizable?(%Close{} = c) do
    pos?(c.quantity) and pos?(c.risk_dollars) and pos?(c.entry_price) and
      is_number(c.pnl_gross) and not is_nil(c.entered_at) and not is_nil(c.exited_at)
  end

  defp pos?(x), do: is_number(x) and x > 0

  defp trade(%Close{} = c) do
    mult = c.multiplier || 1.0

    %{
      session_date: c.session_date,
      entered_at: c.entered_at,
      exited_at: c.exited_at,
      units: c.quantity,
      multiplier: mult,
      unit_risk: c.risk_dollars / c.quantity,
      unit_notional: c.entry_price * mult,
      gross_per_unit: c.pnl_gross / c.quantity,
      cost_r: if(is_number(c.pnl_net), do: (c.pnl_gross - c.pnl_net) / c.risk_dollars)
    }
  end

  defp exposure(exposures, _trades) do
    exposures = exposures || []
    first = List.first(exposures) || %{}
    bucket = Enum.find_value(exposures, & &1[:bucket])

    side =
      Enum.find_value(exposures, :unmapped, fn x ->
        if x[:side] in [:long_market, :short_market], do: x[:side]
      end)

    {first[:symbol], bucket, side}
  end

  defp closes_per_session(%Cell{closes: c, sessions: s})
       when is_integer(c) and is_integer(s) and s > 0,
       do: c / s

  defp closes_per_session(_), do: 1.0

  defp cost_hist_r(trades) do
    case trades |> Enum.map(& &1.cost_r) |> Enum.filter(&is_number/1) do
      [] -> 0.0
      xs -> Enum.sum(xs) / length(xs)
    end
  end

  defp median(xs) do
    sorted = Enum.sort(xs)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, mid),
      else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
  end
end
