defmodule TradingPortfolio.Repo.Migrations.AddObanJobs do
  use Ecto.Migration

  # Pinned so a later Oban upgrade adds its own migration instead of
  # changing what this one did.
  def up, do: Oban.Migrations.up(version: 14)
  def down, do: Oban.Migrations.down(version: 1)
end
