defmodule TradingPortfolio.TrackRecord do
  @moduledoc """
  Is following the plan worth it? (Phase 4.)

  **Before the open** (`store_plan/3`, from the 08:45 step): the plan for
  the morning label is stored with its rules version, and with the capital
  set at Now, at Target and at every preset. A stored plan is never edited
  (a trigger refuses UPDATE). The app is judged on the Now plan.

  **After the close** (`finalize_due/3`, from the 16:15 step): each stored
  plan from an earlier session is measured once, and the result is stored
  once. A session is measured at the *next* session's close, so a trade
  opened that day and closed overnight still counts; today's result is
  shown as provisional until then (`record/1`).

  Four results are compared, each in dollars with every trade counted at
  the same dollars at risk (`risk_unit`: Now capital x trading_live's
  risk-per-trade limit), so they compare which strategies were on, not
  position sizes:

  - **following the plan**: the strategies in the Now capital set;
  - **actually live**: every trading_live strategy that traded;
  - **everything eligible, switched on equally**: every eligible
    trading_live strategy;
  - **nothing on**: zero.

  Only trading_live serves trade-level results, so only its strategies can
  be measured; eligible paper candidates are counted and named in the
  notes, never guessed. Trades belong to the session they were entered in,
  the same as every evidence count.

  "Unproven" until there are #{20} counted sessions **and** following the
  plan is ahead of all three in total.
  """

  import Ecto.Query

  alias TradingPortfolio.{Capital, Plan, PlanJSON, Repo, Rules, Schedule, Snapshots}
  alias TradingPortfolio.Evidence.Close
  alias TradingPortfolio.TrackRecord.{SessionResult, StoredPlan, Variants}

  @sessions_needed 20

  def sessions_needed, do: @sessions_needed

  # --- before the open -------------------------------------------------

  @doc """
  Store the plan for `run`'s session (pure part: `plan_attrs/3`). Returns
  `{:ok, stored}`, `{:skip, reason}`, or `{:error, changeset}` (already
  stored for that session).
  """
  def store_plan(run, sources, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    case plan_attrs(run, sources, now) do
      {:ok, attrs} ->
        %StoredPlan{}
        |> Ecto.Changeset.change(attrs)
        |> Ecto.Changeset.unique_constraint(:session_date)
        |> Repo.insert()

      skip ->
        skip
    end
  end

  @doc """
  The row to store for `run`: the plan for its label at Now, Target and
  every preset. JSON parts are round-tripped through JSON so a plan reads
  the same before and after storage. `{:skip, :no_regime_label}` when
  trading_signal gave no label (there is no plan to judge);
  `{:skip, :after_open}` for a snapshot taken at or after 09:30 ET, so a
  plan is never built with data from the session it is judged on.
  """
  def plan_attrs(%{regime_label: nil}, _sources, _now), do: {:skip, :no_regime_label}

  def plan_attrs(run, sources, %DateTime{} = now) do
    if Time.compare(DateTime.to_time(Schedule.ny(run.taken_at)), ~T[09:30:00]) == :lt,
      do: build_attrs(run, sources, now),
      else: {:skip, :after_open}
  end

  defp build_attrs(run, sources, now) do
    plan = Plan.build(sources, run.regime_label, now: run.taken_at, live_fills: :all)
    now_capital = Capital.now_capital(sources).value
    target = Capital.target_capital()

    capitals =
      [{"now", now_capital}, {"target", target}] ++
        Enum.map(Capital.presets(), &{"preset", &1 * 1.0})

    {:ok,
     %{
       session_date: Schedule.session_date(run.taken_at),
       run_id: run.id,
       regime_label: run.regime_label,
       rules_version: Rules.version(),
       rules_fingerprint: Rules.fingerprint(),
       live_fills: "all",
       levels: "strong",
       live_up: match?({:ok, _}, Map.get(sources, :trading_live)),
       now_capital: now_capital,
       target_capital: target,
       plan: json(PlanJSON.render(plan)),
       capitals: Enum.map(capitals, fn {kind, c} -> json(capital(sources, plan, kind, c)) end),
       eligible: json(eligible(plan)),
       stored_at: Snapshots.stored_time(now)
     }}
  end

  defp capital(sources, plan, kind, c) do
    case Capital.build(sources, plan, c) do
      {:ok, v} ->
        %{
          kind: kind,
          capital: c,
          risk_unit: c * v.limits.risk_per_trade,
          set:
            for {p, s, e} <- v.chosen do
              %{
                app: p.app,
                version_id: p.version_id,
                name: p.name,
                units: s.units,
                cost_round_trip: e.cost_round_trip,
                expected_usd_per_session: e.expected
              }
            end,
          expected_usd_per_session: v.totals.expected_per_session
        }

      {:error, reason} ->
        %{kind: kind, capital: c, risk_unit: nil, set: [], error: reason}
    end
  end

  # The strategies the capital engine considers at the default (strong)
  # level: live rows suggested keep at Strong, and Strong paper candidates.
  defp eligible(plan) do
    live =
      for r <- plan.live || [], r.action == :keep, r.level == :strong do
        %{
          app: :trading_live,
          version_id: r.record.version_id,
          name: r.record.name,
          level: r.level
        }
      end

    paper =
      for r <- plan.candidates, r.level == :strong do
        %{app: r.record.app, version_id: r.record.version_id, name: r.record.name, level: r.level}
      end

    live ++ paper
  end

  defp json(term), do: term |> Jason.encode!() |> Jason.decode!()

  # --- after the close -------------------------------------------------

  @doc """
  Measure and store every stored plan from a session before `today` that
  has no result yet, against `run`'s snapshot. A session whose
  measurement fails (trading_live down) is left for the next close.
  Returns the results stored.
  """
  def finalize_due(run, sources, %Date{} = today, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    due =
      from(p in StoredPlan,
        left_join: r in SessionResult,
        on: r.session_date == p.session_date,
        where: p.session_date < ^today and is_nil(r.id),
        order_by: p.session_date
      )
      |> Repo.all()

    for stored <- due,
        {:ok, attrs} <- [evaluate(stored, sources)],
        {:ok, result} <- [insert_result(stored, run, attrs, now)],
        do: result
  end

  defp insert_result(stored, run, attrs, now) do
    attrs =
      attrs
      |> Map.merge(%{
        session_date: stored.session_date,
        stored_plan_id: stored.id,
        run_id: run.id,
        evaluated_at: Snapshots.stored_time(now)
      })

    %SessionResult{}
    |> Ecto.Changeset.change(attrs)
    |> Ecto.Changeset.unique_constraint(:session_date)
    |> Repo.insert()
  end

  @doc """
  The result of a stored plan from `sources`' trading_live trades. Pure.
  `{:error, reason}` when trading_live is down (nothing can be measured).
  """
  def evaluate(stored, sources) do
    case Map.get(sources, :trading_live) do
      {:ok, %{records: records}} -> {:ok, measure(stored, records)}
      {:ok, _} -> {:error, "trading_live returned no strategies"}
      _ -> {:error, "trading_live is down"}
    end
  end

  defp measure(stored, records) do
    d = stored.session_date
    real_only = stored.live_fills == "real"
    names = Map.new(records, &{&1.version_id, &1[:name]})

    day =
      for rec <- records,
          %Close{} = c <- rec[:closes] || [],
          c.session_date == d,
          not (real_only and c.simulated?),
          do: c

    by_version = Enum.group_by(day, & &1.version_id)
    now = find_capital(stored.capitals, "now")
    target = find_capital(stored.capitals, "target")
    risk_unit = now["risk_unit"]
    plan_set = now["set"] || []
    plan_ids = MapSet.new(plan_set, & &1["version_id"])

    {eligible_live, eligible_paper} =
      Enum.split_with(stored.eligible, &(&1["app"] == "trading_live"))

    eligible_ids = MapSet.new(eligible_live, & &1["version_id"])
    all_ids = MapSet.new(Map.keys(by_version))

    r_sum = fn ids -> ids |> Enum.flat_map(&Map.get(by_version, &1, [])) |> sum(& &1.r) end
    ru = risk_unit || 0.0

    {at_size, unpriced} =
      Enum.reduce(plan_set, {0.0, 0}, fn s, {usd, n} ->
        Enum.reduce(Map.get(by_version, s["version_id"], []), {usd, n}, fn c, {usd, n} ->
          if sizable?(c),
            do: {usd + c.pnl_gross / c.quantity * s["units"] - s["cost_round_trip"], n},
            else: {usd, n + 1}
        end)
      end)

    target_ids = MapSet.new(target["set"] || [], & &1["version_id"])

    notes =
      Enum.reject(
        [
          !stored.live_up &&
            "trading_live was down before the open, so nothing could be sized: not counted",
          stored.live_up && is_nil(risk_unit) &&
            "no capital view before the open (#{now["error"]}): not counted",
          plan_set == [] && stored.live_up && risk_unit &&
            "nothing fit at Now, so following the plan meant nothing on",
          eligible_paper != [] &&
            "#{length(eligible_paper)} eligible paper candidate(s) not measured: their apps serve no trade-level results",
          unpriced > 0 &&
            "#{unpriced} plan trade(s) lack size or dollars at risk, left out of the at-size figure"
        ],
        &(&1 in [false, nil])
      )

    ids = all_ids |> MapSet.union(plan_ids) |> MapSet.union(eligible_ids)

    %{
      counted: stored.live_up and not is_nil(risk_unit),
      risk_unit: risk_unit,
      plan_usd: r_sum.(plan_ids) * ru,
      actual_usd: r_sum.(all_ids) * ru,
      equal_usd: r_sum.(eligible_ids) * ru,
      plan_at_size_usd: at_size,
      actual_at_size_usd: sum(day, &(&1.pnl_net || 0.0)),
      target_usd: r_sum.(target_ids) * (target["risk_unit"] || 0.0),
      trades: %{
        "session" => length(day),
        "plan" => count(by_version, plan_ids),
        "eligible" => count(by_version, eligible_ids),
        "unpriced_at_size" => unpriced
      },
      strategies:
        for id <- Enum.sort(ids) do
          cs = Map.get(by_version, id, [])

          %{
            "version_id" => id,
            "name" => names[id],
            "in_plan" => MapSet.member?(plan_ids, id),
            "eligible" => MapSet.member?(eligible_ids, id),
            "trades" => length(cs),
            "r_sum" => sum(cs, & &1.r)
          }
        end,
      notes: notes
    }
  end

  defp find_capital(capitals, kind), do: Enum.find(capitals, %{}, &(&1["kind"] == kind))

  defp count(by_version, ids),
    do: ids |> Enum.map(&length(Map.get(by_version, &1, []))) |> Enum.sum()

  defp sizable?(%Close{} = c),
    do: is_number(c.pnl_gross) and is_number(c.quantity) and c.quantity > 0

  defp sum(xs, f), do: Enum.reduce(xs, 0.0, &(&2 + f.(&1)))

  # --- reading ---------------------------------------------------------

  @doc """
  Summary of counted results: totals for the four, per-session means, the
  worst session following the plan, and the verdict. Pure.

  `status` is `:beats_all` only with #{20}+ counted sessions and following
  the plan ahead of actually live, everything eligible, and nothing on.
  """
  def summary(results) do
    counted = Enum.filter(results, & &1.counted)
    n = length(counted)
    total = fn f -> sum(counted, f) end

    totals = %{
      plan: total.(& &1.plan_usd),
      actual: total.(& &1.actual_usd),
      equal: total.(& &1.equal_usd),
      nothing: 0.0
    }

    ahead = %{
      actual: totals.plan > totals.actual,
      equal: totals.plan > totals.equal,
      nothing: totals.plan > 0.0
    }

    reasons =
      Enum.reject(
        [
          n < @sessions_needed && "#{n} of #{@sessions_needed} sessions",
          (n > 0 and not ahead.actual) &&
            "not ahead of what was actually live (#{usd(totals.plan - totals.actual)})",
          (n > 0 and not ahead.equal and totals.plan == totals.equal) &&
            "identical to everything eligible switched on equally (the Now set held every measured eligible strategy)",
          (n > 0 and not ahead.equal and totals.plan != totals.equal) &&
            "not ahead of everything eligible switched on equally (#{usd(totals.plan - totals.equal)})",
          (n > 0 and not ahead.nothing) && "not ahead of nothing on (#{usd(totals.plan)})"
        ],
        &(&1 in [false, nil])
      )

    %{
      sessions: n,
      needed: @sessions_needed,
      not_counted: length(results) - n,
      totals: totals,
      per_session: if(n > 0, do: Map.new(totals, fn {k, v} -> {k, v / n} end)),
      worst_plan_session: counted |> Enum.map(& &1.plan_usd) |> Enum.min(fn -> nil end),
      ahead: ahead,
      status:
        if(n >= @sessions_needed and Enum.all?(Map.values(ahead)),
          do: :beats_all,
          else: :unproven
        ),
      reasons: reasons
    }
  end

  defp usd(x) when x < 0, do: "-$" <> :erlang.float_to_binary(-x, decimals: 2)
  defp usd(x), do: "+$" <> :erlang.float_to_binary(x * 1.0, decimals: 2)

  @doc "Every stored result, newest first."
  def results, do: SessionResult |> order_by(desc: :session_date) |> Repo.all()

  @doc "The stored plan for `session_date`, or nil."
  def stored_plan(%Date{} = d), do: StoredPlan |> where(session_date: ^d) |> Repo.one()

  @doc """
  The track record for the page and MCP: summary, stored results (newest
  first), the label each was planned for, and today's provisional result
  (today's stored plan measured against the latest snapshot, or nil).
  `opts`: `:today`, and `:run` / `:sources` to reuse a loaded snapshot.
  """
  def record(opts \\ []) do
    results = results()

    today =
      Keyword.get(opts, :today) || TradingPortfolio.Schedule.session_date(DateTime.utc_now())

    stored = stored_plan(today)
    run = Keyword.get_lazy(opts, :run, &Snapshots.latest/0)

    labels =
      from(p in StoredPlan, select: {p.session_date, p.regime_label}) |> Repo.all() |> Map.new()

    provisional =
      with %StoredPlan{} <- stored,
           false <- Enum.any?(results, &(&1.session_date == today)),
           %{} <- run,
           true <- DateTime.compare(run.taken_at, stored.stored_at) != :lt,
           {:ok, attrs} <- evaluate(stored, opts[:sources] || Snapshots.sources(run)) do
        Map.merge(attrs, %{session_date: today, measured_at: run.taken_at})
      else
        _ -> nil
      end

    plans_by_id =
      from(p in StoredPlan, where: p.id in ^Enum.map(results, & &1.stored_plan_id))
      |> Repo.all()
      |> Map.new(&{&1.id, &1.plan})

    %{
      summary: summary(results),
      results: results,
      labels: labels,
      provisional: provisional,
      stored_today: stored,
      variants: Variants.board(Enum.map(results, &{plans_by_id[&1.stored_plan_id], &1})),
      variants_today: provisional && Variants.score(stored.plan, provisional)
    }
  end
end
