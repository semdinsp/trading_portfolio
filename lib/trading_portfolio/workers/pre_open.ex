defmodule TradingPortfolio.Workers.PreOpen do
  @moduledoc "Oban cron entry for `TradingPortfolio.Schedule.pre_open/1`."
  use Oban.Worker, queue: :schedule, max_attempts: 3, unique: [period: 120]

  @impl Oban.Worker
  def perform(_job) do
    # A down source is stored as down, not raised: only a crash retries.
    case TradingPortfolio.Schedule.pre_open() do
      {:ok, _run} -> :ok
      {:skip, _not_a_trading_day} -> :ok
    end
  end
end
