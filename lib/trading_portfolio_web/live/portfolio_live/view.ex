defmodule TradingPortfolioWeb.PortfolioLive.View do
  @moduledoc """
  Pure helpers behind the plan page: which label is primary, the stale
  note, what each source supplied, capital table rows and cells. No
  socket, no I/O; the panels and the LiveView call these.
  """

  import TradingPortfolioWeb.PortfolioComponents, only: [ny_time: 1, usd: 1]

  alias TradingPortfolio.{Capital, Plan, Schedule, Snapshots}

  # What a down source takes away, for the strip at the top.
  @missing %{
    trading_system: "its paper versions, which are not screened",
    trading_options_sim: "its paper versions, which are not screened",
    trading_pairs: "its paper versions, which are not screened",
    trading_live: "what is live now, its limits, and the whole capital view",
    trading_signal: "today's regime label: pick a label under Alternatives",
    trading_risk: "net liquidation: Now uses the setting"
  }
  @morning_run_by ~T[08:50:00]
  # Intraday runs are 15 minutes apart from 09:45: two missed is a problem.
  @intraday_run_by ~T[10:05:00]
  @intraday_stale_minutes 35
  @paper_apps Plan.paper_apps()

  def primary_label(run, check) do
    case check do
      %{status: "confirmed", label: l} ->
        {l, {:info, "confirmed after the open#{evaluated(check)}"}}

      %{status: "switched", label: l} ->
        {l,
         {:warning,
          "switched after the open: the 08:45 plan was for #{check.morning_label || "no label"}; " <>
            "trading_signal evaluated #{l}#{evaluated(check)}, so its alternative is now the plan"}}

      %{status: "unconfirmed"} ->
        {check.morning_label || run.regime_label,
         {:warning,
          "unconfirmed: trading_signal had not evaluated today's label by 09:45. " <>
            "Read the alternatives as well"}}

      nil ->
        {run.regime_label,
         {:info, "last known label from the #{run.kind} snapshot; confirmed after the open"}}
    end
  end

  @doc """
  The plan's warnings for the page. Once the after-the-open check has a
  live label (confirmed or switched), the morning fallback note no longer
  describes the plan shown, so it is dropped.
  """
  def plan_warnings(nil, _check), do: []

  def plan_warnings(plan, %{status: status}) when status in ["confirmed", "switched"],
    do: Enum.reject(plan.warnings, &Plan.fallback_note?/1)

  def plan_warnings(plan, _check), do: plan.warnings

  @doc """
  The plan panel's title and a short status for its header, so a switched
  or alternative plan is visible without reading the strip below.
  Returns `{title, {color, text} | nil}`.
  """
  def plan_heading(view_regime, _check) when is_binary(view_regime),
    do: {"Alternative plan: #{view_regime}", {"info", "not today's plan"}}

  def plan_heading(_, %{status: "confirmed"} = c),
    do: {"Today's plan", {"success", "confirmed#{at(c)}"}}

  def plan_heading(_, %{status: "switched"} = c),
    do:
      {"Today's plan (switched)",
       {"warning", "switched#{at(c)} · was #{c.morning_label || "no label"}"}}

  def plan_heading(_, %{status: "unconfirmed"}),
    do: {"Today's plan", {"warning", "unconfirmed"}}

  def plan_heading(_, _), do: {"Today's plan", {"base-content", "morning label"}}

  defp at(%{evaluated_at: %DateTime{} = t}),
    do: " " <> (t |> TradingPortfolio.Market.ny() |> Calendar.strftime("%H:%M ET"))

  defp at(_), do: ""

  @doc """
  Running strategies for the plan table: those that fit the plan's regime
  first, then the ones running outside the plan (off-regime, unproven).
  """
  def plan_rows(plan), do: Enum.sort_by(running(plan), &(&1.fit != :fits))

  @doc "True for a running strategy that is not part of the plan's regime."
  def outside_plan?(row), do: row.fit != :fits

  def evaluated(%{evaluated_at: %DateTime{} = t}), do: " (evaluated #{ny_time(t)})"
  def evaluated(_), do: ""

  def stale(run, now, today) do
    hours = DateTime.diff(now, run.taken_at, :hour)
    run_date = Schedule.session_date(run.taken_at)
    ny_now = now |> Schedule.ny() |> DateTime.to_time()

    cond do
      Schedule.trading_day?(today) and run_date != today and
          Time.compare(ny_now, @morning_run_by) != :lt ->
        "no snapshot yet today: the 08:45 run has not happened (is the server running?). " <>
          "Everything below is from #{ny_time(run.taken_at)}"

      Schedule.trading_day?(today) and Schedule.market_hours?(now) and
        Time.compare(ny_now, @intraday_run_by) != :lt and
          DateTime.diff(now, run.taken_at, :minute) > @intraday_stale_minutes ->
        "the 15-minute snapshots have stopped (is the server running the current code?). " <>
          "Everything below is from #{ny_time(run.taken_at)}"

      hours >= Snapshots.stale_hours() ->
        "the latest snapshot is #{hours} hours old (#{ny_time(run.taken_at)}): " <>
          "everything below is from then"

      true ->
        nil
    end
  end

  def compare({:ok, a}, {:ok, b}), do: Capital.compare(a, b)
  def compare(_, _), do: nil

  def base_limits(src) do
    case Capital.limits(src) do
      {:ok, l} -> l
      _ -> nil
    end
  end

  @doc "A New York time, with the day only when it isn't `now`'s: `10:30 ET`, `Tue 29 Dec 08:45 ET`."
  def clock(%DateTime{} = at, %DateTime{} = now) do
    at = Schedule.ny(at)
    same_day? = DateTime.to_date(at) == Schedule.session_date(now)
    Calendar.strftime(at, if(same_day?, do: "%H:%M ET", else: "%a %-d %b %H:%M ET"))
  end

  def missing(app), do: Map.get(@missing, app, "its data")

  # What an "ok" source supplied to the snapshot, in a few words. Real
  # data in the tile shows the source is up without relying on colour.
  def health_fact(app, {:ok, %{records: recs}}, _now)
      when app in @paper_apps,
      do: "#{length(recs)} on paper"

  def health_fact(:trading_live, {:ok, %{records: recs}}, _now),
    do: "#{Enum.count(recs, & &1[:live?])} running"

  def health_fact(:trading_signal, {:ok, %{label: label} = r}, _now) when is_binary(label),
    do: if(r[:source] in [:last_change, :last_session], do: "#{label} (last known)", else: label)

  def health_fact(
        :trading_risk,
        {:ok, %{value: v, currency: cur}},
        %{source: :trading_risk} = now
      )
      when is_number(v),
      do: if(cur in ["USD", nil], do: usd(v), else: "#{usd(now.value)} (#{cur})")

  def health_fact(:trading_risk, {:ok, %{value: v, currency: cur}}, _now) when is_number(v),
    do: "#{round(v)} #{cur}"

  def health_fact(_app, _source, _now), do: "ok"

  # Up, but nothing in it: worth a look (amber), not an error.
  def supplied_nothing?({:ok, %{records: []}}), do: true
  def supplied_nothing?(_), do: false

  def edited?(nil), do: false

  def edited?(o),
    do:
      Enum.any?([o.risk_per_trade, o.max_open_risk, o.max_gross_notional], &is_number/1) or
        Enum.any?(o.buckets, fn {_, b} -> Enum.any?(Map.values(b), &is_number/1) end)

  # Strategy rows for the side-by-side Now / compare table, in one order.
  def capital_rows({:ok, now}, {:ok, cmp}) do
    ids = fn v -> Enum.map(v.chosen, fn {p, _, _} -> p.version_id end) end
    order = Enum.uniq(ids.(cmp) ++ ids.(now))
    profiles = Map.new(now.chosen ++ cmp.chosen, fn {p, _, _} -> {p.version_id, p} end)
    Enum.map(order, &%{profile: profiles[&1], now: cell(now, &1), cmp: cell(cmp, &1)})
  end

  def capital_rows(_, _), do: []

  def cell(view, id) do
    case Enum.find(view.chosen, fn {p, _, _} -> p.version_id == id end) do
      {_, s, e} ->
        {:in, s, e}

      nil ->
        case Enum.find(view.no_fit, &(&1.profile.version_id == id)) do
          %{min_capital: c, limit: l} ->
            {:out, "fits from #{usd(c)} (#{limit_text(l)})"}

          nil ->
            case Enum.find(view.skipped, &(&1.profile.version_id == id)) do
              %{reason: r} -> {:out, r}
              nil -> {:out, "not in the set"}
            end
        end
    end
  end

  def limit_text({:bucket_open_risk, b}), do: "#{b} bucket open risk"
  def limit_text({:bucket_gross_notional, b}), do: "#{b} bucket notional"
  def limit_text(name), do: name |> to_string() |> String.replace("_", " ")

  def count(rows, action), do: Enum.count(rows || [], &(&1.action == action))

  def running(plan), do: Enum.filter(plan.live || [], & &1.record.live?)
end
