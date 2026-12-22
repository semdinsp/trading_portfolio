defmodule TradingPortfolio.Plan do
  @moduledoc """
  Builds the evidence half of the daily plan from one fetch of every
  source. Pure: `build/3` takes `Fetcher.fetch_all/0`'s result and a
  regime label.

  Answers questions 1 and 2:

    1. Should anything live now change? (`live` rows: keep / consider pausing)
    2. Which strategies suit this regime? (`paper` rows: candidate / watch)

  Capital (question 3) is `TradingPortfolio.Capital`'s, which reads these
  levels and can never change them.

  ## Joining paper and live

  A trading_live strategy and its source version (`source_version_id`)
  are two records of one strategy. Both are shown and never pooled. The
  level a decision uses is:

    * the paper record's, while the live record is below the sample floor;
    * otherwise the more conservative of the two (strong > leaning >
      negative), after `Eligibility.cross_check/2` has capped a sign
      disagreement at Thin.
  """

  alias TradingPortfolio.Evidence.Eligibility
  alias TradingPortfolio.Evidence.Eligibility.Cell
  alias TradingPortfolio.Rules

  @vols ~w(calm normal stressed)
  @trends ~w(up chop down)

  @doc "Every label trading_signal can produce (`<vol>|<trend>`)."
  def labels, do: for(v <- @vols, t <- @trends, do: "#{v}|#{t}")

  @doc """
  The plan for `regime`. `sources` is `%{app => {:ok, data} | {:error, reason}}`.
  """
  def build(sources, regime, opts \\ []) do
    paper = paper_records(sources)
    live = live_records(sources)
    paper_by_id = Map.new(paper, &{&1.version_id, &1})

    live_rows =
      Enum.map(live, fn rec ->
        live_cell = Eligibility.cell_for(rec.cells, regime, rec)
        source = rec.source_version_id && Map.get(paper_by_id, rec.source_version_id)
        paper_cell = source && Eligibility.cell_for(source.cells, regime, source)
        {paper_cell, live_cell} = cross(paper_cell, live_cell)
        level = decision_level(paper_cell, live_cell)

        %{
          record: Map.drop(rec, [:closes, :cells]),
          source: source && Map.drop(source, [:report, :cells]),
          live_cell: live_cell,
          paper_cell: paper_cell,
          level: level,
          action: if(rec.live?, do: Rules.action(:live, level), else: nil)
        }
      end)

    live_now_ids =
      live_rows
      |> Enum.filter(& &1.record.live?)
      |> MapSet.new(& &1.record.source_version_id)

    paper_rows =
      paper
      |> Enum.reject(&MapSet.member?(live_now_ids, &1.version_id))
      |> Enum.map(fn rec ->
        cell = Eligibility.cell_for(rec.cells, regime, rec)

        live_cell =
          Enum.find_value(live_rows, fn r ->
            r.record.source_version_id == rec.version_id && r.live_cell
          end)

        {cell, _} = cross(cell, live_cell)
        %{record: Map.drop(rec, [:report, :cells]), cell: cell, level: cell.level}
      end)
      |> Enum.map(&Map.put(&1, :action, Rules.action(:paper, &1.level)))

    all_cells =
      Enum.map(paper_rows, & &1.cell) ++ Enum.map(live_rows, & &1.live_cell)

    %{
      regime: regime,
      rules_version: Rules.version(),
      rules_fingerprint: Rules.fingerprint(),
      built_at: Keyword.get(opts, :now, DateTime.utc_now()),
      health: health(sources),
      live: Enum.sort_by(live_rows, &{not &1.record.live?, level_rank(&1.level) * -1}),
      changes: Enum.filter(live_rows, &(&1.action == :consider_pausing)),
      candidates: paper_rows |> Enum.filter(&(&1.action in [:candidate, :watch])) |> sort_rows(),
      not_listed: Enum.count(paper_rows, &is_nil(&1.action)),
      screening: Eligibility.screening_summary(all_cells)
    }
  end

  @doc "A plan for every label: the primary is `build/3` for the last known one."
  def alternatives(sources, opts \\ []),
    do: Map.new(labels(), &{&1, build(sources, &1, opts)})

  @doc "Per-source status, for the top of the page."
  def health(sources) do
    Enum.map(TradingPortfolio.Sources.apps(), fn app ->
      case Map.get(sources, app) do
        {:ok, _} -> %{app: app, status: :ok, error: nil}
        {:error, reason} -> %{app: app, status: :down, error: format_error(reason)}
        nil -> %{app: app, status: :down, error: "not fetched"}
      end
    end)
  end

  # --- records --------------------------------------------------------

  defp paper_records(sources) do
    for app <- [:trading_system, :trading_options_sim, :trading_pairs],
        {:ok, %{records: recs}} <- [Map.get(sources, app)],
        rec <- recs,
        rec.stage in Rules.get(:paper_stages) do
      cells = if rec.report, do: Eligibility.from_report(rec.report), else: %{}
      Map.put(rec, :cells, cells)
    end
  end

  defp live_records(sources) do
    case Map.get(sources, :trading_live) do
      {:ok, %{records: recs}} ->
        Enum.map(recs, fn rec ->
          rec
          |> Map.put(:r_unit, :stop_distance)
          |> Map.put(:cells, Eligibility.from_closes(rec[:closes] || []))
        end)

      _ ->
        []
    end
  end

  defp cross(%Cell{} = p, %Cell{} = l), do: Eligibility.cross_check(p, l)
  defp cross(p, l), do: {p, l}

  defp decision_level(nil, live), do: live.level

  defp decision_level(paper, live) do
    live_full? = Eligibility.meets_floor?(live.closes, live.sessions)

    cond do
      conflict?(paper) -> :thin
      live_full? and paper.level == :thin -> live.level
      live_full? -> Enum.min_by([paper.level, live.level], &level_rank/1)
      true -> paper.level
    end
  end

  defp conflict?(%Cell{reasons: reasons}), do: Enum.any?(reasons, &(&1 =~ "disagree on sign"))

  @doc false
  def level_rank(:strong), do: 3
  def level_rank(:leaning), do: 2
  def level_rank(:negative), do: 0
  def level_rank(:thin), do: 1

  defp sort_rows(rows),
    do: Enum.sort_by(rows, &{-level_rank(&1.level), -((&1.cell.lcb95_adjusted || -1.0e9) * 1.0)})

  defp format_error(r) when is_binary(r), do: r
  defp format_error(r), do: inspect(r)
end
