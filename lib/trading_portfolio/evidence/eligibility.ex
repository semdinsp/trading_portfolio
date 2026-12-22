defmodule TradingPortfolio.Evidence.Eligibility do
  @moduledoc """
  Decides whether a strategy version is *eligible* in a regime. Pure.

  Evidence only: capital never enters this module, so more capital can
  never make a strategy eligible.

  ## Two inputs, one classifier

    * `from_closes/1`: individual closes (`TradingPortfolio.Evidence.Close`),
      used for trading_live, whose own regime table counts trades rather
      than sessions.
    * `from_report/1`: a paper app's `/versions/:id/regime_edge`, already
      entry-labelled, net and session-clustered, normalised by
      `TradingPortfolio.Sources.Normalize.regime_report/2`.

  Both produce the same `%Cell{}` and go through `classify/1`.

  ## Method (`TradingPortfolio.Rules` holds every threshold)

  1. Churn closes are dropped. Every close is bucketed by its **entry**
     regime. Unlabelled closes count toward the overall mean only.
  2. Averaged by session: a session's value is the mean net R of its
     closes; a regime's mean is the mean of its session values.
  3. `lcb95_adjusted` is the regime mean minus `z_adjusted(k) * sd / sqrt(n)`,
     with `z_adjusted(k)` = Φ⁻¹(1 − 0.05/k) and k = the labelled regimes
     meeting the floor. This is trading_system's definition, so a figure
     computed here from trading_live's trades is the same statistic the
     paper apps report.
  4. Blended mean (called `shrunk_mean` in code and JSON):
     `(n * regime + k0 * overall) / (n + k0)`, n = sessions in
     the regime, k0 = `:shrink_prior_sessions`.
  5. Level, for a cell with at least `:min_closes` and `:min_sessions`:
     Strong if `lcb95_adjusted > 0` (and the blended mean is > 0), Leaning
     if the blended mean is > 0, otherwise Negative. Anything less is Thin.
  6. Fragile: the blended mean is <= 0 once the best
     `:fragility_drop_best` sessions are removed. Needs per-session values,
     so a report-based cell has `fragile?: :unknown`.

  `cross_check/2` then caps a version at Thin where its paper app and
  trading_live disagree on sign.
  """

  alias TradingPortfolio.Evidence.Close
  alias TradingPortfolio.Rules

  @uncategorized ["uncategorized", "", nil]

  defmodule Cell do
    @moduledoc "Evidence for one record (app + version) in one entry regime."
    defstruct [
      :app,
      :version_id,
      :source_version_id,
      :regime,
      :r_unit,
      :basis,
      :closes,
      :sessions,
      :regime_mean,
      :sd,
      :lcb95_adjusted,
      :z_adjusted,
      :overall_mean,
      :overall_sessions,
      :shrunk_mean,
      :mean_without_best,
      :level,
      fragile?: false,
      sign_conflict?: false,
      reasons: []
    ]

    @type level :: :strong | :leaning | :thin | :negative
    @type t :: %__MODULE__{}
  end

  @type level :: Cell.level()

  # --- trade path -----------------------------------------------------

  @doc """
  Evaluate every regime a record traded in, from its closes. `closes`
  must all belong to one record (one app, one version_id); mixing raises,
  because pooling two records is what the rules forbid.

  Returns `%{regime => %Cell{}}`.
  """
  @spec from_closes([Close.t()]) :: %{String.t() => Cell.t()}
  def from_closes([]), do: %{}

  def from_closes([%Close{app: app, version_id: vid} | _] = closes) do
    Enum.each(closes, fn
      %Close{app: ^app, version_id: ^vid} -> :ok
      c -> raise ArgumentError, "mixed records: #{app}/#{vid} with #{c.app}/#{c.version_id}"
    end)

    closes |> Enum.reject(& &1.churn?) |> evaluate_closes()
  end

  defp evaluate_closes([]), do: %{}

  defp evaluate_closes(closes) do
    overall = session_values(closes)
    overall_mean = mean(Map.values(overall))
    labelled = closes |> Enum.reject(&(&1.entry_regime in @uncategorized))

    raw =
      labelled
      |> Enum.group_by(& &1.entry_regime)
      |> Enum.map(fn {regime, cs} -> {regime, cs, session_values(cs)} end)

    k = Enum.count(raw, fn {_, cs, by} -> meets_floor?(length(cs), map_size(by)) end)
    z_adj = z_adjusted(k)
    first = hd(closes)

    Map.new(raw, fn {regime, cs, by_session} ->
      values = Map.values(by_session)
      n = length(values)
      sd = sample_sd(values)
      regime_mean = mean(values)

      cell = %Cell{
        app: first.app,
        version_id: first.version_id,
        source_version_id: first.source_version_id,
        regime: regime,
        r_unit: first.r_unit,
        basis: :trades,
        closes: length(cs),
        sessions: n,
        regime_mean: regime_mean,
        sd: sd,
        z_adjusted: z_adj,
        lcb95_adjusted: bound(regime_mean, sd, n, z_adj),
        overall_mean: overall_mean,
        overall_sessions: map_size(overall),
        mean_without_best: without_best(by_session, overall)
      }

      {regime, classify(cell)}
    end)
  end

  # --- report path ----------------------------------------------------

  @doc """
  Cells from a normalised regime report (see
  `TradingPortfolio.Sources.Normalize.regime_report/2`). Returns
  `%{regime => %Cell{}}`.
  """
  @spec from_report(map()) :: %{String.t() => Cell.t()}
  def from_report(%{label_basis: "entry"} = report) do
    overall = report.overall

    report.buckets
    |> Enum.reject(&(&1.regime in @uncategorized))
    |> Map.new(fn b ->
      cell = %Cell{
        app: report.app,
        version_id: report.version_id,
        source_version_id: report[:source_version_id],
        regime: b.regime,
        r_unit: report.r_unit,
        basis: :source_report,
        closes: b.n_closes,
        sessions: b.n_sessions,
        regime_mean: b.mean,
        sd: b[:sd],
        z_adjusted: b[:z_adjusted],
        lcb95_adjusted: b[:lcb95_adjusted],
        overall_mean: overall.mean,
        overall_sessions: overall.n_sessions,
        mean_without_best: :unknown
      }

      {b.regime, cell |> classify() |> cap_backfilled(report)}
    end)
  end

  def from_report(%{label_basis: other}) do
    raise ArgumentError,
          "regime report labelled by #{inspect(other)}; only entry-labelled evidence is accepted"
  end

  # Entry buckets that include backfilled (end-of-session) labels are not
  # entry evidence; see the :entry_labels_live_from rule.
  defp cap_backfilled(cell, report) do
    with %Date{} = cutoff <- Map.get(Rules.get(:entry_labels_live_from), report.app),
         %Date{} = start <- window_start(report),
         :lt <- Date.compare(start, cutoff) do
      cap_thin(
        cell,
        "window starts #{start}; #{report.app} labels before #{cutoff} were backfilled " <>
          "from the session's end-of-day label, not observed at entry"
      )
    else
      _ -> cell
    end
  end

  defp window_start(%{window: %{"start" => start}}) when is_binary(start) do
    case Date.from_iso8601(start) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp window_start(_), do: nil

  @doc """
  The cell for one regime, or a Thin placeholder when the record has no
  closes (or none the source reports) in it.
  """
  @spec cell_for(%{String.t() => Cell.t()}, String.t(), map()) :: Cell.t()
  def cell_for(cells, regime, record) do
    case Map.fetch(cells, regime) do
      {:ok, cell} ->
        cell

      :error ->
        %Cell{
          app: record.app,
          version_id: record.version_id,
          source_version_id: record[:source_version_id],
          regime: regime,
          r_unit: record[:r_unit],
          closes: 0,
          sessions: 0,
          level: :thin,
          reasons: ["no closes entered in #{regime} (or below the source's reporting floor)"]
        }
    end
  end

  # --- classification -------------------------------------------------

  @doc """
  Shrink, then level. Shared by both paths.
  """
  @spec classify(Cell.t()) :: Cell.t()
  def classify(%Cell{} = cell) do
    k0 = Rules.get(:shrink_prior_sessions)
    shrunk = shrink(cell.regime_mean, cell.sessions, cell.overall_mean, k0)
    cell = %{cell | shrunk_mean: shrunk}

    {level, reasons} =
      cond do
        not meets_floor?(cell.closes, cell.sessions) ->
          {:thin,
           [
             "#{cell.closes} closes over #{cell.sessions} sessions; needs " <>
               "#{Rules.get(:min_closes)} and #{Rules.get(:min_sessions)}"
           ]}

        not is_number(cell.regime_mean) or is_nil(shrunk) ->
          {:thin, ["no regime mean available"]}

        is_number(cell.lcb95_adjusted) and cell.lcb95_adjusted > 0 and shrunk > 0 ->
          {:strong, []}

        shrunk > 0 ->
          {:leaning, ["blended mean > 0, lcb95_adjusted #{fmt(cell.lcb95_adjusted)} not > 0"]}

        true ->
          {:negative, ["blended mean #{fmt(shrunk)} <= 0"]}
      end

    fragile? =
      case cell.mean_without_best do
        :unknown -> :unknown
        nil -> false
        m -> level in [:strong, :leaning] and m <= 0
      end

    reasons =
      if fragile? == true,
        do:
          reasons ++
            ["turns negative without its best #{Rules.get(:fragility_drop_best)} sessions"],
        else: reasons

    %{cell | level: level, fragile?: fragile?, reasons: reasons}
  end

  @doc """
  The same version can run on paper and in trading_live. The two records
  are never pooled; but where both have at least `:sign_conflict_min_closes`
  closes in the regime and their blended means disagree on sign, both are
  capped at Thin with the reason. Signs are unit-free, so no R is compared
  across apps.

  Returns `{paper_cell, live_cell}`.
  """
  @spec cross_check(Cell.t(), Cell.t()) :: {Cell.t(), Cell.t()}
  def cross_check(%Cell{} = paper, %Cell{} = live) do
    min = Rules.get(:sign_conflict_min_closes)

    conflict? =
      paper.closes >= min and live.closes >= min and is_number(paper.shrunk_mean) and
        is_number(live.shrunk_mean) and
        positive?(paper.shrunk_mean) != positive?(live.shrunk_mean)

    if conflict? do
      why =
        "#{paper.app} and #{live.app} disagree on sign in #{paper.regime} " <>
          "(#{paper.closes} and #{live.closes} closes)"

      {%{cap_thin(paper, why) | sign_conflict?: true},
       %{cap_thin(live, why) | sign_conflict?: true}}
    else
      {paper, live}
    end
  end

  defp cap_thin(cell, why), do: %{cell | level: :thin, reasons: cell.reasons ++ [why]}
  defp positive?(x), do: x > 0

  @doc """
  Multiplicity: how many versions and cells were screened, how many had a
  full sample, and how many Strong results 5% of them would produce by
  luck alone if none had any real effect. (Each source already corrects
  for its own regimes with a Bonferroni z; this is the screen across
  versions, which nothing corrects.)
  """
  @spec screening_summary([Cell.t()]) :: map()
  def screening_summary(cells) do
    tested = Enum.count(cells, &meets_floor?(&1.closes, &1.sessions))

    %{
      versions_screened: cells |> Enum.map(&{&1.app, &1.version_id}) |> Enum.uniq() |> length(),
      cells_screened: length(cells),
      cells_with_full_sample: tested,
      could_pass_by_luck: Float.round(tested * Rules.get(:lcb_alpha), 1),
      strong: Enum.count(cells, &(&1.level == :strong)),
      leaning: Enum.count(cells, &(&1.level == :leaning))
    }
  end

  # --- statistics -----------------------------------------------------

  @doc false
  # Missing counts never pass: in Elixir `nil >= 20` is true.
  def meets_floor?(closes, sessions) when is_integer(closes) and is_integer(sessions),
    do: closes >= Rules.get(:min_closes) and sessions >= Rules.get(:min_sessions)

  def meets_floor?(_closes, _sessions), do: false

  @doc false
  def session_values(closes) do
    closes
    |> Enum.group_by(& &1.session_date)
    |> Map.new(fn {date, cs} -> {date, mean(Enum.map(cs, & &1.r))} end)
  end

  @doc false
  def shrink(nil, _n, overall, _k), do: overall
  def shrink(_regime, _n, nil, _k), do: nil
  def shrink(regime, n, overall, k), do: (n * regime + k * overall) / (n + k)

  defp without_best(by_session, overall) do
    drop = Rules.get(:fragility_drop_best)
    best = by_session |> Enum.sort_by(&elem(&1, 1), :desc) |> Enum.take(drop) |> Map.new()
    rest = Map.drop(by_session, Map.keys(best))

    if map_size(rest) == 0 do
      nil
    else
      overall_rest = overall |> Map.drop(Map.keys(best)) |> Map.values()

      shrink(
        mean(Map.values(rest)),
        map_size(rest),
        mean(overall_rest),
        Rules.get(:shrink_prior_sessions)
      )
    end
  end

  defp bound(nil, _sd, _n, _z), do: nil
  defp bound(_mean, nil, _n, _z), do: nil
  defp bound(mean, sd, n, z), do: mean - z * sd / :math.sqrt(n)

  @doc """
  One-sided z for `k` regimes tested: Φ⁻¹(1 − 0.05/k), by bisection; k of
  0 or 1 gives 1.645. Same method and rounding as trading_system's
  `Trading.regime_edge_z/1`.
  """
  @spec z_adjusted(non_neg_integer()) :: float()
  def z_adjusted(k) when k <= 1, do: TradingCore.Stats.z(:p95)

  def z_adjusted(k) do
    p = Rules.get(:lcb_alpha) / k
    tail = fn z -> 0.5 * :math.erfc(z / :math.sqrt(2)) end

    {lo, hi} =
      Enum.reduce(1..60, {0.0, 10.0}, fn _, {lo, hi} ->
        mid = (lo + hi) / 2
        if tail.(mid) > p, do: {mid, hi}, else: {lo, mid}
      end)

    Float.round((lo + hi) / 2, 3)
  end

  @doc false
  def mean([]), do: nil
  def mean(xs), do: Enum.sum(xs) / length(xs)

  @doc false
  def sample_sd(xs) when length(xs) < 2, do: nil

  def sample_sd(xs) do
    m = mean(xs)
    :math.sqrt(Enum.sum(Enum.map(xs, &((&1 - m) ** 2))) / (length(xs) - 1))
  end

  defp fmt(nil), do: "—"
  defp fmt(x), do: :erlang.float_to_binary(x * 1.0, decimals: 3)
end
