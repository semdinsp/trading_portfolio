defmodule TradingPortfolio.Snapshots.Cache do
  @moduledoc """
  Decoded snapshot sources, kept in ETS by run id so open pages don't each
  re-read and re-decode the same ~1.5 MB of blobs. A run's sources never
  change once recorded, so an entry is never stale; only the newest
  `@keep` runs are kept (the page needs the latest, the
  session's pre-open one and the previous session's).
  """
  use GenServer

  alias TradingPortfolio.Snapshots
  alias TradingPortfolio.Snapshots.Run

  @table __MODULE__
  @keep 4

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "`Snapshots.sources/1`, decoded once per run."
  def sources(%Run{id: id} = run) do
    # Not started (a node that picked up this code without a restart):
    # read directly rather than fail the page.
    if :ets.whereis(@table) == :undefined, do: Snapshots.sources(run), else: cached(id, run)
  end

  defp cached(id, run) do
    case :ets.lookup(@table, id) do
      [{^id, _at, sources}] ->
        sources

      [] ->
        sources = Snapshots.sources(run)
        :ets.insert(@table, {id, System.monotonic_time(), sources})
        prune()
        sources
    end
  end

  defp prune do
    if :ets.info(@table, :size) > @keep do
      # Ids and times only: never copy the decoded sources out.
      :ets.select(@table, [{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
      |> Enum.sort_by(fn {_, at} -> at end, :desc)
      |> Enum.drop(@keep)
      |> Enum.each(fn {id, _} -> :ets.delete(@table, id) end)
    end
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end
end
