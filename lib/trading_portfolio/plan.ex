defmodule TradingPortfolio.Plan do
  @moduledoc """
  Builds the evidence half of the daily plan from one fetch of every
  source. Pure: `build/3` takes `Fetcher.fetch_all/0`'s result and a
  regime label.

  Answers questions 1 and 2:

    1. Should anything live now change? (`live` rows: keep / consider pausing)
    2. Which strategies suit this regime? (`paper` rows: candidate / watch)

  Capital (question 3) is phase 2 (a planned `TradingPortfolio.Capital`),
  which will read these levels and can never change them.

  ## Joining paper and live

  A trading_live strategy and its source version (`source_version_id`)
  are two records of one strategy. Both are shown and never pooled. The
  level a decision uses is:

    * the paper record's, while the live record is below the sample floor;
    * otherwise the more conservative of the two (strong > leaning >
      negative), after `Eligibility.cross_check/2` has capped a sign
      disagreement at Thin.

  ## Real or all trading_live fills

  `opts[:live_fills]` is `:all` (default: real and simulated fills, the
  larger sample) or `:real` (broker fills only). Paper records are not
  affected. The choice is echoed as `live_fills` so a reader always knows
  which sample a live level rests on.

  ## Missing sources are never "no change"

  A live record whose paper source app is down gets no action: its level
  would rest on the live record alone, and the missing paper record could
  be negative or conflicting. When trading_live itself is down, `live` and
  `changes` are `nil` (unknown, not empty), and `warnings` says so: the
  paper candidates may include versions that are already live.
  """

  alias TradingPortfolio.Evidence.Eligibility
  alias TradingPortfolio.Evidence.Eligibility.Cell
  alias TradingPortfolio.Rules

  @paper_apps [:trading_system, :trading_options_sim, :trading_pairs]
  @doc "The apps whose paper versions are screened."
  def paper_apps, do: @paper_apps
  # A regime label older than this (calendar days, NY) relative to the
  # snapshot is flagged: covers a weekend plus a holiday.
  @stale_regime_days 4
  @vols ~w(calm normal stressed)
  @trends ~w(up chop down)

  @doc "Every label trading_signal can produce (`<vol>|<trend>`)."
  def labels, do: for(v <- @vols, t <- @trends, do: "#{v}|#{t}")

  @doc """
  The plan for `regime`. `sources` is `%{app => {:ok, data} | {:error, reason}}`.
  """
  def build(sources, regime, opts \\ []) do
    built_at = Keyword.get(opts, :now, DateTime.utc_now())
    health = health(sources)
    down = for h <- health, h.status != :ok, into: MapSet.new(), do: h.app
    live_up? = not MapSet.member?(down, :trading_live)

    paper = paper_records(sources)
    live_fills = Keyword.get(opts, :live_fills, :all)
    live = live_records(sources, live_fills)
    paper_by_id = Map.new(paper, &{&1.version_id, &1})

    today = ny_date(built_at)
    live_rows = Enum.map(live, &live_row(&1, regime, paper_by_id, down, today, live_fills))

    live_now_ids =
      live_rows
      |> Enum.filter(& &1.record.live?)
      |> MapSet.new(& &1.record.source_version_id)

    live_cells_by_source =
      Enum.group_by(live_rows, & &1.record.source_version_id, & &1.live_cell)

    paper_rows =
      paper
      |> Enum.reject(&MapSet.member?(live_now_ids, &1.version_id))
      |> Enum.map(fn rec ->
        cell = Eligibility.cell_for(rec.cells, regime, rec)

        # Every live copy of this version (re-promotions), each checked on
        # its own; never pooled.
        cell =
          live_cells_by_source
          |> Map.get(rec.version_id, [])
          |> Enum.reduce(cell, fn live_cell, acc -> acc |> cross(live_cell) |> elem(0) end)

        %{record: Map.drop(rec, [:report, :cells]), cell: cell, level: cell.level}
      end)
      |> Enum.map(&Map.put(&1, :action, Rules.action(:paper, &1.level)))

    all_cells =
      Enum.map(paper_rows, & &1.cell) ++ Enum.map(live_rows, & &1.live_cell)

    %{
      regime: regime,
      regime_session_date: regime_session_date(sources),
      session_date: today,
      live_fills: live_fills,
      rules_version: Rules.version(),
      rules_fingerprint: Rules.fingerprint(),
      built_at: built_at,
      health: health,
      warnings: warnings(sources, down, built_at),
      live:
        if(live_up?,
          do: Enum.sort_by(live_rows, &{not &1.record.live?, level_rank(&1.level) * -1})
        ),
      changes: if(live_up?, do: Enum.filter(live_rows, &(&1.action == :consider_pausing))),
      candidates: paper_rows |> Enum.filter(&(&1.action in [:candidate, :watch])) |> sort_rows(),
      not_listed: Enum.count(paper_rows, &is_nil(&1.action)),
      screening: Eligibility.screening_summary(all_cells)
    }
  end

  defp live_row(rec, regime, paper_by_id, down, today, live_fills) do
    live_cell = Eligibility.cell_for(rec.cells, regime, rec)
    source = rec.source_version_id && Map.get(paper_by_id, rec.source_version_id)
    paper_cell = source && Eligibility.cell_for(source.cells, regime, source)
    {paper_cell, live_cell} = cross(paper_cell, live_cell)
    level = decision_level(paper_cell, live_cell)
    unresolved = source_unavailable(rec, source, down)
    diverging = diverging(paper_cell, live_cell)
    meant_for = meant_for(rec, source)
    fit = fit(regime, meant_for)

    action =
      cond do
        not rec.live? -> nil
        unresolved -> nil
        rec[:active] != true -> nil
        diverging && Rules.action(:live, level) == :keep -> nil
        true -> Rules.action(:live, level)
      end

    notes =
      Enum.reject(
        [
          unresolved,
          diverging,
          (rec.live? and rec[:active] == nil) &&
            "activity unknown (trading_live reports none for a strategy without trades)"
        ],
        &(&1 in [nil, false])
      )

    %{
      record: Map.drop(rec, [:closes, :evidence_closes, :cells]),
      source: source && Map.drop(source, [:report, :cells]),
      live_cell: live_cell,
      paper_cell: paper_cell,
      level: level,
      action: action,
      diverging?: is_binary(diverging),
      meant_for: meant_for,
      fit: fit,
      paper_missing: paper_missing(rec, source, unresolved),
      today: today_trades(rec[:closes] || [], today, live_fills),
      # Today split by fill type, whatever the fills toggle says: trading_live
      # simulated fills (paper trading inside trading_live) and real fills.
      today_by_fill: %{
        simulated: today_trades(Enum.filter(rec[:closes] || [], & &1.simulated?), today, :all),
        real: today_trades(rec[:closes] || [], today, :real)
      },
      notes: notes
    }
  end

  # Why a running strategy has no paper record to show, or nil when it
  # has one. Only quarantine and test_portfolio versions are fetched, so a
  # source at discovery or retired can't be told apart here.
  defp paper_missing(_rec, %{}, _unresolved), do: nil
  defp paper_missing(%{source_version_id: nil}, nil, _), do: "no paper source recorded"
  defp paper_missing(_rec, nil, unresolved) when is_binary(unresolved), do: "source app down"

  defp paper_missing(rec, nil, nil),
    do:
      "source version not on paper in #{rec[:source_app] || "its app"} (discovery or retired): not screened"

  # The labels where this strategy's decision level (paper and live,
  # combined as for today's) is Strong or Leaning: what its evidence says
  # it is for. trading_live itself runs every strategy in every regime.
  defp meant_for(rec, source),
    do: for(l <- labels(), level_in(rec, source, l) in [:strong, :leaning], do: l)

  defp level_in(rec, source, label) do
    live_cell = Eligibility.cell_for(rec.cells, label, rec)
    paper_cell = source && Eligibility.cell_for(source.cells, label, source)
    {p, l} = cross(paper_cell, live_cell)
    decision_level(p, l)
  end

  # How today's label sits with a strategy's evidence: :fits (Strong or
  # Leaning today), :off_regime (Strong or Leaning only in other labels),
  # :unproven (in none).
  defp fit(regime, meant_for) do
    cond do
      regime in meant_for -> :fits
      meant_for != [] -> :off_regime
      true -> :unproven
    end
  end

  # Closes entered on `today`'s session (NY), in the chosen fill sample:
  # what the strategy has actually done today, as of the snapshot.
  defp today_trades(closes, today, live_fills) do
    todays =
      closes
      |> live_sample(live_fills)
      |> Enum.filter(&(&1.session_date == today and not Map.get(&1, :churn?, false)))

    %{
      closes: length(todays),
      r: todays |> Enum.map(& &1.r) |> Enum.filter(&is_number/1) |> Enum.sum(),
      pnl_net: todays |> Enum.map(& &1.pnl_net) |> Enum.filter(&is_number/1) |> Enum.sum()
    }
  end

  defp ny_date(%DateTime{} = at), do: TradingPortfolio.Market.session_date(at)

  # Paper positive, live negative in this regime (raw means, any sample
  # size from :divergence_min_live_closes): a note, or nil.
  defp diverging(%Cell{regime_mean: p} = paper, %Cell{regime_mean: l} = live)
       when is_number(p) and is_number(l) and p > 0 and l < 0 do
    if live.closes >= Rules.get(:divergence_min_live_closes) do
      "diverging: paper #{paper.app} mean #{Float.round(p * 1.0, 3)} (#{paper.closes} closes) " <>
        "but live mean #{Float.round(l * 1.0, 3)} (#{live.closes} closes); live is not " <>
        "confirming paper, so no keep"
    end
  end

  defp diverging(_paper, _live), do: nil

  # Why the paper record of a live strategy could not be read, or nil.
  defp source_unavailable(%{source_version_id: nil}, _source, _down), do: nil
  defp source_unavailable(_rec, %{} = _source, _down), do: nil

  defp source_unavailable(rec, nil, down) do
    candidates = if rec[:source_app], do: [rec.source_app], else: @paper_apps

    case Enum.filter(candidates, &MapSet.member?(down, &1)) do
      [] -> nil
      apps -> "paper record unavailable: #{Enum.join(apps, ", ")} down; no suggestion"
    end
  end

  defp warnings(sources, down, built_at) do
    regime_date = regime_session_date(sources)
    as_of = TradingPortfolio.Market.session_date(built_at)

    [
      MapSet.member?(down, :trading_live) &&
        "trading_live is down: what is live now is unknown, and paper candidates " <>
          "may include versions already live",
      (paper_down = Enum.filter(@paper_apps, &MapSet.member?(down, &1))) != [] &&
        "paper sources down: #{Enum.join(paper_down, ", ")}; their versions are not screened",
      fallback_note(Map.get(sources, :trading_signal), regime_date),
      (match?(%Date{}, regime_date) and Date.diff(as_of, regime_date) > @stale_regime_days) &&
        "regime label is from session #{regime_date}, #{Date.diff(as_of, regime_date)} days " <>
          "before this snapshot: it may be stale"
    ]
    |> Enum.filter(&is_binary/1)
  end

  @fallback_prefix "no live regime label yet"

  @doc """
  True for the warning that the morning label is a fallback. The page
  drops it once the after-the-open check has a live label.
  """
  def fallback_note?(warning), do: String.starts_with?(warning, @fallback_prefix)

  defp fallback_note({:ok, %{source: :last_change, label: label}}, date),
    do:
      "#{@fallback_prefix} (trading_signal hasn't evaluated one this session): " <>
        "using #{label}, the label after its last change on #{date}"

  defp fallback_note({:ok, %{source: :last_session}}, date),
    do:
      "#{@fallback_prefix} (trading_signal hasn't evaluated one this session): " <>
        "using the last recorded session's label from #{date}"

  defp fallback_note(_, _), do: nil

  defp regime_session_date(sources) do
    case Map.get(sources, :trading_signal) do
      {:ok, %{session_date: %Date{} = d}} -> d
      _ -> nil
    end
  end

  @doc "A plan for every label: the primary is `build/3` for the last known one."
  def alternatives(sources, opts \\ []),
    do: Map.new(labels(), &{&1, build(sources, &1, opts)})

  @doc """
  `latest` with its evidence held at `morning`'s (the session's pre-open
  sources, or `%{}` without one), for a snapshot taken during the session.
  Pure.

  The day's plan is the 08:45 one: a part-finished session must not change
  levels, suggestions or the capital set. So paper records are the
  morning's, and each trading_live record gets `:evidence_closes`, its
  closes as of the morning. What is running, today's closes, limits and
  which sources are up stay as in `latest`; a source that is down in
  `latest` stays down.
  """
  def hold_evidence(latest, morning, %Date{} = session_date) do
    latest
    |> Map.new(fn
      {app, {:ok, _} = now} when app in @paper_apps ->
        case Map.get(morning, app) do
          {:ok, _} = held -> {app, held}
          _ -> {app, now}
        end

      {:trading_live, {:ok, %{records: recs} = data}} ->
        held = morning_closes(morning)

        recs =
          for rec <- recs do
            closes =
              Map.get_lazy(held, rec.version_id, fn ->
                Enum.reject(rec[:closes] || [], &(&1.session_date == session_date))
              end)

            Map.put(rec, :evidence_closes, closes)
          end

        {:trading_live, {:ok, %{data | records: recs}}}

      other ->
        other
    end)
  end

  defp morning_closes(%{trading_live: {:ok, %{records: recs}}}),
    do: Map.new(recs, &{&1.version_id, &1[:closes] || []})

  defp morning_closes(_), do: %{}

  @doc "The closes a trading_live record is judged on (see `hold_evidence/3`)."
  def evidence_closes(rec), do: rec[:evidence_closes] || rec[:closes] || []

  @doc """
  Today's dollars for the strategies in the plan. Pure.

  Membership comes from `morning` (a plan for the same label built from the
  pre-open snapshot): the running strategies that fit the label. Trades come
  from `plan`, the latest one. Deciding membership from the latest plan would
  let today's results pick the strategies: one that lost enough to stop
  fitting, or was switched off, would leave and take its loss with it.

  Returns `{:ok, totals}` with simulated and real fills apart (never added
  together), or `{:unknown, reason}` when there is no morning plan to use.
  `missing` counts members the latest snapshot no longer lists.
  """
  def session_pnl(nil, _plan), do: {:unknown, "no snapshot from before the open"}

  def session_pnl(%{live: nil}, _plan),
    do: {:unknown, "trading_live was down before the open"}

  def session_pnl(_morning, %{live: nil}), do: {:unknown, "trading_live is down"}

  def session_pnl(morning, plan) do
    ids =
      for r <- morning.live, r.record.live?, r.fit == :fits, into: MapSet.new() do
        r.record.version_id
      end

    rows = Enum.filter(plan.live, &(&1.record.version_id in ids))

    {:ok,
     %{
       members: MapSet.size(ids),
       missing: MapSet.size(ids) - length(rows),
       simulated: fill_total(rows, :simulated),
       real: fill_total(rows, :real)
     }}
  end

  @doc "Today's closes and net dollars across live `rows`, for one fill type."
  def fill_total(rows, kind) when kind in [:simulated, :real] do
    %{
      closes: rows |> Enum.map(& &1.today_by_fill[kind].closes) |> Enum.sum(),
      pnl_net: rows |> Enum.map(& &1.today_by_fill[kind].pnl_net) |> Enum.sum()
    }
  end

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
    for app <- @paper_apps,
        {:ok, %{records: recs}} <- [Map.get(sources, app)],
        rec <- recs,
        rec.stage in Rules.get(:paper_stages) do
      cells = if rec.report, do: Eligibility.from_report(rec.report), else: %{}
      Map.put(rec, :cells, cells)
    end
  end

  defp live_records(sources, live_fills) when live_fills in [:all, :real] do
    case Map.get(sources, :trading_live) do
      {:ok, %{records: recs}} ->
        Enum.map(recs, fn rec ->
          rec
          |> Map.put(:r_unit, :stop_distance)
          |> Map.put(
            :cells,
            Eligibility.from_closes(live_sample(evidence_closes(rec), live_fills))
          )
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

  defp conflict?(%Cell{sign_conflict?: conflict?}), do: conflict?

  defp level_rank(:strong), do: 3
  defp level_rank(:leaning), do: 2
  defp level_rank(:negative), do: 0
  defp level_rank(:thin), do: 1

  defp sort_rows(rows),
    do: Enum.sort_by(rows, &{-level_rank(&1.level), -((&1.cell.lcb95_adjusted || -1.0e9) * 1.0)})

  defp format_error(r) when is_binary(r), do: r
  defp format_error(r), do: inspect(r)

  defp live_sample(closes, :all), do: closes
  defp live_sample(closes, :real), do: Enum.reject(closes, & &1.simulated?)
end
