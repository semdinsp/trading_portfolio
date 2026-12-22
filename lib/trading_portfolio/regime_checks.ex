defmodule TradingPortfolio.RegimeChecks do
  @moduledoc """
  Stores the outcome of the after-the-open check: whether trading_signal's
  label for today's session matched the 08:45 plan (`confirmed`), differed
  (`switched`, so the matching alternative becomes the plan), or never came
  by 09:45 (`unconfirmed`). One row per session; a trigger refuses UPDATE.
  """

  import Ecto.Query

  alias TradingPortfolio.Repo
  alias TradingPortfolio.RegimeChecks.Check

  @statuses ~w(confirmed switched unconfirmed)

  def statuses, do: @statuses

  @doc "Record the session's outcome. A second outcome for a session is refused."
  def record(attrs) do
    status = Map.fetch!(attrs, :status)
    true = status in @statuses

    # Stored as UTC whatever zone the caller used.
    attrs =
      Map.new(attrs, fn
        {k, %DateTime{} = dt} -> {k, TradingPortfolio.Snapshots.stored_time(dt)}
        kv -> kv
      end)

    %Check{}
    |> Ecto.Changeset.change(attrs)
    |> Ecto.Changeset.unique_constraint(:session_date)
    |> Repo.insert()
  end

  @doc "The outcome for `session_date`, or nil while it is still open."
  def for_date(%Date{} = d), do: Check |> where(session_date: ^d) |> Repo.one()
end
