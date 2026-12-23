defmodule TradingPortfolio.Capital.Selection do
  @moduledoc """
  Choose the set of strategies to run together at one capital. Pure.

  1. Each sized strategy is converted to expected net dollars per session
     from its blended mean, with costs recalculated at its size, and to a
     lower bound from `lcb95_adjusted`.
  2. Rank by the lower bound per dollar of peak capital used (from its own
     real trades' overlap), not by raw E(R).
  3. Add in rank order. Skip a strategy that breaks a set-level limit
     (open risk, gross notional, bucket caps, measured from trades that
     really overlapped), that shares a bet (symbol family + market side)
     whose combined per-trade risk would exceed the per-trade cap, or that
     doesn't improve expected dollars relative to the set's worst session.
  4. Capital nobody qualifies for is left idle.
  """

  alias TradingPortfolio.Capital.{Costs, Profile}

  @doc """
  Economics of a profile at `units`: expected and lower-bound net dollars
  per session, per-session replay of its real trades, and its exposure
  intervals.
  """
  def economics(%Profile{} = p, units) do
    risk = units * p.unit_risk
    cost = Costs.round_trip(p.asset, units, p.unit_notional)
    per_trade = fn r -> (r + p.cost_hist_r) * risk - cost end

    replay =
      Enum.reduce(p.trades, %{}, fn t, acc ->
        Map.update(
          acc,
          t.session_date,
          t.gross_per_unit * units - cost,
          &(&1 + t.gross_per_unit * units - cost)
        )
      end)

    intervals =
      Enum.map(p.trades, fn t ->
        %{
          from: t.entered_at,
          to: t.exited_at,
          notional: units * t.unit_notional,
          risk: units * t.unit_risk,
          bucket: p.bucket
        }
      end)

    notional_peak = peak(intervals, & &1.notional)

    %{
      units: units,
      risk: risk,
      cost_round_trip: cost,
      expected: per_trade.(p.blended_r) * p.closes_per_session,
      lower: if(is_number(p.lcb_r), do: per_trade.(p.lcb_r) * p.closes_per_session),
      replay: replay,
      intervals: intervals,
      peak_capital: max(notional_peak, units * p.unit_notional)
    }
  end

  @doc """
  `candidates` are `{profile, size, economics}` for strategies that fit
  alone. Returns `%{chosen, skipped, totals}`.
  """
  def choose(candidates, capital, limits) do
    ranked = Enum.sort_by(candidates, &rank_key/1)
    init = %{chosen: [], skipped: []}

    result =
      Enum.reduce(ranked, init, fn {p, size, econ} = cand, acc ->
        case check(cand, acc.chosen, capital, limits) do
          :ok ->
            %{acc | chosen: acc.chosen ++ [cand]}

          {:skip, why} ->
            %{
              acc
              | skipped: acc.skipped ++ [%{profile: p, size: size, economics: econ, reason: why}]
            }
        end
      end)

    Map.put(result, :totals, totals(result.chosen, capital))
  end

  @doc "Totals for a chosen set."
  def totals(chosen, capital) do
    intervals = Enum.flat_map(chosen, fn {_, _, e} -> e.intervals end)
    # Peak capital from trades that really overlapped; never below the
    # largest single position.
    used =
      if chosen == [],
        do: 0.0,
        else:
          max(
            peak(intervals, & &1.notional),
            chosen |> Enum.map(fn {_, _, e} -> e.peak_capital end) |> Enum.max()
          )

    days = daily(chosen) |> Map.values() |> Enum.sort()
    lowers = Enum.map(chosen, fn {_, _, e} -> e.lower end)

    %{
      capital: capital,
      capital_used: used,
      idle_capital: max(capital - used, 0.0),
      peak_open_risk: peak(intervals, & &1.risk),
      expected_per_session: chosen |> Enum.map(fn {_, _, e} -> e.expected end) |> Enum.sum(),
      lower_per_session: if(Enum.all?(lowers, &is_number/1), do: Enum.sum(lowers)),
      worst_session: List.first(days),
      worst_5_sessions: Enum.take(days, 5),
      sessions_replayed: length(days)
    }
  end

  # --- checks ---------------------------------------------------------

  defp check({p, size, econ}, chosen, capital, limits) do
    with :ok <- positive(econ),
         :ok <- same_bet(p, size, chosen, capital, limits),
         :ok <- set_limits(econ, chosen, capital, limits, p),
         :ok <- improves({p, size, econ}, chosen) do
      :ok
    end
  end

  defp positive(%{expected: e}) when e > 0, do: :ok
  defp positive(_), do: {:skip, "expected dollars <= 0 after costs at this size"}

  defp same_bet(p, size, chosen, capital, limits) do
    same = Enum.filter(chosen, fn {q, _, _} -> bet(q) == bet(p) end)
    cap = (limits[:risk_per_trade] || 0) * capital
    combined = size.risk + Enum.sum(Enum.map(same, fn {_, s, _} -> s.risk end))

    if same != [] and combined > cap + 1.0e-9 do
      names = Enum.map_join(same, ", ", fn {q, _, _} -> q.name || q.version_id end)
      {family, side} = bet(p)
      {:skip, "same bet as #{names} (#{family}, #{side}): they share one per-trade risk cap"}
    else
      :ok
    end
  end

  defp set_limits(econ, chosen, capital, limits, p) do
    intervals = econ.intervals ++ Enum.flat_map(chosen, fn {_, _, e} -> e.intervals end)
    bucket = Enum.find(limits[:buckets] || [], &(&1.name == p.bucket)) || %{}
    in_bucket = Enum.filter(intervals, &(&1.bucket == p.bucket and not is_nil(p.bucket)))

    [
      {"open risk", peak(intervals, & &1.risk), limits[:max_open_risk]},
      {"gross notional", peak(intervals, & &1.notional), limits[:max_gross_notional]},
      {"#{p.bucket} bucket open risk", peak(in_bucket, & &1.risk), bucket[:max_open_risk]},
      {"#{p.bucket} bucket gross notional", peak(in_bucket, & &1.notional),
       bucket[:max_gross_notional]}
    ]
    |> Enum.find_value(:ok, fn {name, used, pct} ->
      if is_number(pct) and used > pct * capital + 1.0e-9,
        do:
          {:skip, "set would break the #{name} limit (#{round(used)} > #{round(pct * capital)})"}
    end)
  end

  defp improves(_cand, []), do: :ok

  defp improves(cand, chosen) do
    if score(chosen ++ [cand]) > score(chosen),
      do: :ok,
      else: {:skip, "doesn't improve expected dollars relative to the set's worst session"}
  end

  # Expected dollars per session per dollar of the set's worst session loss.
  defp score(set) do
    expected = set |> Enum.map(fn {_, _, e} -> e.expected end) |> Enum.sum()
    worst = set |> daily() |> Map.values() |> Enum.min(fn -> 0.0 end)
    expected / max(-worst, 1.0)
  end

  defp daily(set) do
    Enum.reduce(set, %{}, fn {_, _, e}, acc ->
      Map.merge(acc, e.replay, fn _, a, b -> a + b end)
    end)
  end

  defp bet(%Profile{family: f, side: s}), do: {f || "unknown", s || :unmapped}

  defp rank_key({_p, _size, e}) do
    lower = if is_number(e.lower), do: e.lower / max(e.peak_capital, 1.0), else: :nolower
    {lower == :nolower, if(lower == :nolower, do: 0, else: -lower), -e.expected}
  end

  @doc "Peak of `fun` summed over intervals that were open at the same time."
  def peak(intervals, fun) do
    intervals
    |> Enum.flat_map(fn i -> [{i.from, 1, fun.(i)}, {i.to, 0, -fun.(i)}] end)
    # Exits (0) before entries (1) at the same instant.
    |> Enum.sort_by(fn {t, kind, _} -> {DateTime.to_unix(t, :microsecond), kind} end)
    |> Enum.reduce({0.0, 0.0}, fn {_, _, d}, {cur, mx} -> {cur + d, max(mx, cur + d)} end)
    |> elem(1)
  end
end
