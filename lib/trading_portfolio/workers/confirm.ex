defmodule TradingPortfolio.Workers.Confirm do
  @moduledoc "Oban cron entry for `TradingPortfolio.Schedule.confirm/1`, each minute 09:31-09:45."
  use Oban.Worker, queue: :schedule, max_attempts: 1, unique: [period: 50]

  @impl Oban.Worker
  def perform(_job) do
    case TradingPortfolio.Schedule.confirm() do
      {:ok, _check} -> :ok
      # Not evaluated yet: the next minute's run tries again.
      :waiting -> :ok
      {:skip, _reason} -> :ok
      # Lost a race with another run for the same session: already decided.
      {:error, %Ecto.Changeset{}} -> :ok
    end
  end
end
