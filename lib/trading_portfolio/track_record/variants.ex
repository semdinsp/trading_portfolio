defmodule TradingPortfolio.TrackRecord.Variants do
  @moduledoc """
  Several plans scored side by side, every session, to learn which rule
  works.

  Each variant is a set of the trading_live strategies that were running
  at 08:45, picked from the stored plan's frozen `live_now` rows (their
  level, and since 2026-12-22 their regime fit). Nothing new is stored:
  a variant's result for a session is the sum, over its strategies, of
  the net R they made that session (`SessionResult.strategies`), times the
  session's `risk_unit`. That is the same measure as "actually live" in
  the track record, so every variant compares which strategies were on,
  never their sizes, and a variant can be added later and scored on every
  past session.

  A variant whose rule needs a field an older stored plan lacks (regime
  fit) is `nil` for that session, and the board ranks variants only over
  the sessions every variant can be scored on.
  """

  @variants [
    %{
      key: :all_running,
      name: "Everything running",
      rule: "every strategy running in trading_live (what it does today)"
    },
    %{
      key: :pause_negative,
      name: "Pause Negative",
      rule: "everything running except Negative in today's label (follow 'consider pausing')"
    },
    %{
      key: :skip_off_regime,
      name: "Skip off-regime",
      rule: "everything running except strategies whose evidence is only in other labels"
    },
    %{
      key: :fits_today,
      name: "Strong + Leaning today",
      rule: "only strategies Strong or Leaning in today's label"
    },
    %{
      key: :strong_today,
      name: "Strong today",
      rule: "only strategies Strong in today's label"
    },
    %{key: :nothing, name: "Nothing on", rule: "no strategies"}
  ]

  @doc "Every variant: `%{key, name, rule}`, in board order before ranking."
  def list, do: @variants

  @doc """
  The strategies each variant switches on, from a stored plan's JSON:
  `%{key => MapSet.t() | nil}`; nil when the plan lacks what the rule
  needs, or when trading_live was down (no `live_now`).
  """
  def sets(%{"live_now" => rows}) when is_list(rows) do
    fit? = Enum.all?(rows, &Map.has_key?(&1, "regime_fit"))
    ids = fn keep? -> rows |> Enum.filter(keep?) |> MapSet.new(& &1["version_id"]) end

    %{
      all_running: ids.(fn _ -> true end),
      pause_negative: ids.(&(&1["level"] != "negative")),
      skip_off_regime: if(fit?, do: ids.(&(&1["regime_fit"] != "off_regime"))),
      fits_today: ids.(&(&1["level"] in ["strong", "leaning"])),
      strong_today: ids.(&(&1["level"] == "strong")),
      nothing: MapSet.new()
    }
  end

  def sets(_plan), do: Map.new(@variants, &{&1.key, nil})

  @doc """
  Each variant's dollars for one session: `%{key => float | nil}`.
  `result` is a stored or provisional result (`strategies`, `risk_unit`).
  """
  def score(plan_json, result) do
    r_by_id = Map.new(strategies(result), &{&1["version_id"], &1["r_sum"] || 0.0})
    unit = risk_unit(result)

    Map.new(sets(plan_json), fn
      {key, nil} ->
        {key, nil}

      {key, set} ->
        {key, unit && Enum.reduce(set, 0.0, &(&2 + Map.get(r_by_id, &1, 0.0))) * unit}
    end)
  end

  @doc """
  The board over counted sessions, given `[{plan_json, result}]`: one row
  per variant with sessions, total, per session and worst session, over
  the sessions every variant can be scored on; best total first. `leader`
  is the top key once there is any session, `nil` before.
  """
  def board(pairs) do
    scored =
      for {plan, result} <- pairs, result_counted?(result), do: score(plan, result)

    common = Enum.filter(scored, fn s -> Enum.all?(Map.values(s), &is_number/1) end)
    n = length(common)

    rows =
      @variants
      |> Enum.map(fn v ->
        values = Enum.map(common, & &1[v.key])
        total = Enum.sum(values) * 1.0

        Map.merge(v, %{
          sessions: n,
          total: total,
          per_session: if(n > 0, do: total / n),
          worst: Enum.min(values, fn -> nil end)
        })
      end)
      |> Enum.sort_by(&(-&1.total))

    %{
      rows: rows,
      sessions: n,
      skipped: length(scored) - n,
      leader: if(n > 0, do: hd(rows).key)
    }
  end

  defp strategies(%{strategies: s}) when is_list(s), do: s
  defp strategies(%{"strategies" => s}) when is_list(s), do: s
  defp strategies(_), do: []

  defp risk_unit(%{risk_unit: u}) when is_number(u), do: u
  defp risk_unit(%{"risk_unit" => u}) when is_number(u), do: u
  defp risk_unit(_), do: nil

  defp result_counted?(%{counted: c}), do: c == true
  defp result_counted?(%{"counted" => c}), do: c == true
  defp result_counted?(_), do: false
end
