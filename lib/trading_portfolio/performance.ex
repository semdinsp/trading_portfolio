defmodule TradingPortfolio.Performance do
  @moduledoc """
  Performance by plan, for the /performance page: the last 30 days and all
  time, plus one row per session.

  Nothing new is measured here. Every figure comes from the stored session
  results (`TradingPortfolio.TrackRecord`), so it uses the same measure as
  the track record: every trade at the same dollars at risk, which compares
  which strategies were on, never their sizes.

  The plans compared:

  - **Following the plan**: the stored plan's Now capital set (`plan_usd`);
  - **Actually live**: every trading_live strategy that traded
    (`actual_usd`, simulated fills included);
  - **Everything eligible, equally** (`equal_usd`);
  - every plan variant (`TrackRecord.Variants`), scored from the stored
    plan and the session's per-strategy results.

  Only counted sessions are used. A plan that can't be scored on a session
  (a variant whose rule needs a field an older stored plan lacks) skips
  that session, so each plan shows its own session count.
  """

  import Ecto.Query

  alias TradingPortfolio.Repo
  alias TradingPortfolio.TrackRecord
  alias TradingPortfolio.TrackRecord.{StoredPlan, Variants}

  @window_days 30

  @regimes for vol <- ~w(calm normal stressed), trend <- ~w(up chop down), do: "#{vol}|#{trend}"

  def window_days, do: @window_days

  @doc "The 9 regime labels, calm to stressed, each up, chop, down."
  def regimes, do: @regimes

  @doc """
  The plans in display order: `%{key, name, rule}`.
  """
  def plans do
    [
      %{key: :plan, name: "Following the plan", rule: "the stored plan's Now capital set"},
      %{
        key: :actual,
        name: "Actually live",
        rule: "every trading_live strategy that traded, simulated fills included"
      },
      %{key: :equal, name: "Everything eligible, equally", rule: "every eligible strategy on"}
    ] ++ Enum.map(Variants.list(), &Map.update!(&1, :key, fn k -> {:variant, k} end))
  end

  @doc "Load stored results and plans, then `build/2`."
  def load(today) do
    results = TrackRecord.results()
    ids = Enum.map(results, & &1.stored_plan_id)

    plans =
      from(p in StoredPlan, where: p.id in ^ids)
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    sessions =
      for r <- results do
        stored = plans[r.stored_plan_id]
        {stored && stored.plan, stored && stored.regime_label, r}
      end

    build(sessions, today)
  end

  @doc """
  Pure part. `sessions` is `[{plan_json, regime_label, result}]`. Returns
  `%{plans, last_30, all_time, by_regime, rows, not_counted, since}`:

  - `last_30` / `all_time`: `%{key => stats}` with `sessions`, `total`,
    `per_session`, `wins` (sessions above 0), `best`, `worst`;
  - `by_regime`: all time, `%{regime_label => %{key => stats}}`, each
    session filed under the label its plan was made for;
  - `rows`: counted sessions in the last 30 days, newest first, each with
    `session_date`, `regime_label`, `trades` and `values` (`%{key => usd | nil}`).
  """
  def build(sessions, %Date{} = today) do
    since = Date.add(today, -@window_days)

    scored =
      for {plan, label, r} <- sessions, r.counted do
        %{
          session_date: r.session_date,
          regime_label: label,
          trades: r.trades && r.trades["session"],
          values: values(plan, r)
        }
      end
      |> Enum.sort_by(& &1.session_date, {:desc, Date})

    recent = Enum.filter(scored, &(Date.compare(&1.session_date, since) != :lt))

    %{
      plans: plans(),
      last_30: stats(recent),
      all_time: stats(scored),
      by_regime:
        scored |> Enum.group_by(& &1.regime_label) |> Map.new(fn {l, rs} -> {l, stats(rs)} end),
      rows: recent,
      not_counted: Enum.count(sessions, fn {_, _, r} -> !r.counted end),
      since: since
    }
  end

  defp values(plan, r) do
    variants = if plan, do: Variants.score(plan, r), else: %{}

    Map.merge(
      %{plan: r.plan_usd, actual: r.actual_usd, equal: r.equal_usd},
      Map.new(Variants.list(), fn v -> {{:variant, v.key}, variants[v.key]} end)
    )
  end

  defp stats(rows) do
    Map.new(plans(), fn %{key: key} ->
      vals = for row <- rows, is_number(row.values[key]), do: row.values[key]
      n = length(vals)
      total = Enum.sum(vals) * 1.0

      {key,
       %{
         sessions: n,
         total: if(n > 0, do: total),
         per_session: if(n > 0, do: total / n),
         wins: Enum.count(vals, &(&1 > 0)),
         best: Enum.max(vals, fn -> nil end),
         worst: Enum.min(vals, fn -> nil end)
       }}
    end)
  end
end
