defmodule TradingPortfolio.Market do
  @moduledoc """
  US-equities session time, in one place: the New York zone, the 09:30
  open, and the session date of an instant. Pure.
  """

  @tz "America/New_York"
  @open ~T[09:30:00]

  @doc "The exchange time zone."
  def tz, do: @tz

  @doc "The regular-session open, New York time."
  def open, do: @open

  @doc "`dt` in New York."
  def ny(%DateTime{} = dt), do: DateTime.shift_zone!(dt, @tz)

  @doc "The US-equities session date (New York) of an instant."
  def session_date(nil), do: nil
  def session_date(%DateTime{} = dt), do: dt |> ny() |> DateTime.to_date()

  @doc "The UTC instants where New York `date` starts and the next day starts."
  def day_bounds(%Date{} = date) do
    start = fn d -> d |> DateTime.new!(~T[00:00:00], @tz) |> DateTime.shift_zone!("Etc/UTC") end
    {start.(date), start.(Date.add(date, 1))}
  end
end
