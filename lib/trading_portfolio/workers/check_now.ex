defmodule TradingPortfolio.Workers.CheckNow do
  @moduledoc """
  The page's "Check now": one snapshot on request
  (`TradingPortfolio.Schedule.check_now/1`). It runs in the same
  one-at-a-time queue as the scheduled snapshots, and at most one is
  accepted every two minutes, across every open page, because each reads
  every source app in full.
  """
  @period_s 120

  use Oban.Worker, queue: :schedule, max_attempts: 1, unique: [period: @period_s]

  def period_s, do: @period_s

  @impl Oban.Worker
  def perform(_job) do
    {:ok, _run} = TradingPortfolio.Schedule.check_now()
    :ok
  end
end
