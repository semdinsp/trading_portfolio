defmodule TradingPortfolio.Snapshots.CacheTest do
  use TradingPortfolio.DataCase, async: true

  alias TradingPortfolio.{Fixtures, Repo, Snapshots}
  alias TradingPortfolio.Snapshots.{Cache, SourceSnapshot}

  test "a run's sources are decoded once, then served from the cache" do
    {:ok, run} = Snapshots.record(Fixtures.sources([]), "manual")
    first = Cache.sources(run)
    assert first == Snapshots.sources(run)

    # Gone from the database, still served: the second read never queried it.
    Repo.delete_all(SourceSnapshot)
    assert Cache.sources(run) == first
    assert Snapshots.sources(run) == %{}
  end
end
