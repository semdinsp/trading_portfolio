defmodule TradingPortfolio.Workers.Intraday do
  @moduledoc "Oban cron entry for `TradingPortfolio.Schedule.intraday/1`, every 15 minutes."
  # One attempt: the next run is 15 minutes away.
  use Oban.Worker, queue: :schedule, max_attempts: 1, unique: [period: 300]

  @impl Oban.Worker
  def perform(_job) do
    case TradingPortfolio.Schedule.intraday() do
      {:ok, _run} -> :ok
      {:skip, _reason} -> :ok
    end
  end
end
