defmodule TradingPortfolio.Capital do
  @moduledoc """
  Which eligible strategies fit together at a capital, and at what size
  (question 3). Pure: takes the sources and a built `Plan`.

  **Eligibility is the plan's, never this module's.** The strategies
  considered are the plan's live rows suggested `keep` and its paper
  candidates (plus `watch` rows in exploratory mode), at the levels the
  plan gave them. Capital only decides fit, so more capital can never make
  a strategy eligible; `TradingPortfolio.CapitalTest` checks that.

  Limits are trading_live's percentages (`get_allocation_state`), applied
  at the simulated capital. Nothing is written anywhere: changing capital
  recalculates only.

  Trade-level data exists today only in trading_live. Paper candidates are
  listed as `unavailable` with the gap until their apps serve closed trades
  with size and dollars at risk (see `docs/SOURCE_CONTRACTS.md`).

  Everything here is simulated from past results, never annualised.
  """

  alias TradingPortfolio.Plan
  alias TradingPortfolio.Capital.{Profile, Selection, Sizing}

  @label "simulated from past results"
  # Warn when trading_live's account_equity setting is this far from Now.
  @equity_gap_warn 0.10

  # Configured capital settings (now fallback, target, presets).
  defp settings, do: Application.get_env(:trading_portfolio, :capital, [])

  def presets, do: Keyword.get(settings(), :presets, [12_000, 25_000, 50_000, 100_000, 250_000])

  @doc """
  The capital view at `capital`. `opts[:levels]` is `:strong` (default)
  or `:exploratory` (Strong + Leaning). `opts[:limits]` is a what-if
  override of trading_live's percentages (see `with_overrides/2`); it is
  applied to this calculation only and never saved anywhere.
  """
  def build(sources, plan, capital, opts \\ []) do
    levels = Keyword.get(opts, :levels, :strong)

    with {:ok, limits} <- limits(sources, Keyword.get(opts, :limits)) do
      profiles = profiles(sources, plan, levels, limits)
      {usable, unavailable} = Enum.split_with(profiles, &is_nil(&1.unavailable))

      {fits, no_fit} =
        Enum.reduce(usable, {[], []}, fn p, {fits, no_fit} ->
          case Sizing.size(p, capital, limits) do
            {:ok, size} -> {fits ++ [{p, size, Selection.economics(p, size.units)}], no_fit}
            {:no_fit, why} -> {fits, no_fit ++ [Map.put(why, :profile, p)]}
          end
        end)

      selection = Selection.choose(fits, capital, limits)

      {:ok,
       %{
         label: @label,
         capital: capital,
         levels: levels,
         regime: plan.regime,
         rules_version: plan.rules_version,
         live_fills: plan.live_fills,
         chosen: selection.chosen,
         skipped: selection.skipped,
         no_fit: no_fit,
         unavailable: unavailable,
         totals: selection.totals,
         limits: limits
       }}
    end
  end

  @doc "One capital view per preset, plus a table row each."
  def preset_table(sources, plan, opts \\ []) do
    with {:ok, _} <- limits(sources, Keyword.get(opts, :limits)) do
      rows =
        for c <- Keyword.get(opts, :presets, presets()) do
          {:ok, view} = build(sources, plan, c, opts)

          next =
            view.no_fit
            |> Enum.filter(&is_number(&1.min_capital))
            |> Enum.min_by(& &1.min_capital, fn -> nil end)

          %{
            capital: c,
            fits: length(view.chosen),
            strategies: Enum.map(view.chosen, fn {p, _, _} -> p.version_id end),
            expected_per_session: view.totals.expected_per_session,
            worst_session: view.totals.worst_session,
            idle_capital: view.totals.idle_capital,
            next_unlocked:
              next &&
                %{
                  version_id: next.profile.version_id,
                  name: next.profile.name,
                  at_capital: next.min_capital
                }
          }
        end

      {:ok, rows}
    end
  end

  @doc """
  What changes from `now` to `target` (two `build/4` results): strategies
  added or dropped, sizes that grow, and the capital at which each
  change happens.
  """
  def compare(now, target) do
    ids = fn view -> Map.new(view.chosen, fn {p, s, _} -> {p.version_id, {p, s}} end) end
    {a, b} = {ids.(now), ids.(target)}

    %{
      added:
        for {id, {p, _}} <- b, not Map.has_key?(a, id) do
          %{version_id: id, name: p.name, at_capital: unlock_capital(now, id)}
        end,
      dropped:
        for({id, {p, _}} <- a, not Map.has_key?(b, id), do: %{version_id: id, name: p.name}),
      grown:
        for {id, {p, s_target}} <- b,
            {_, s_now} = Map.get(a, id, {nil, nil}),
            s_now,
            s_target.units > s_now.units do
          %{
            version_id: id,
            name: p.name,
            units_now: s_now.units,
            units_target: s_target.units,
            next_unit_at_capital: s_now.next_unit_capital
          }
        end
    }
  end

  @fx_stale_days 4

  @doc """
  The "Now" capital: trading_risk's latest net liquidation in USD, else
  the setting. A non-USD figure is converted with trading_risk's rate for
  that currency (`get_account_equity`), and `note` shows the sum; with no
  rate the setting is used and a warning says why. A rate older than
  #{@fx_stale_days} days is used but warned. Also warns when
  trading_live's `account_equity` differs from Now by more than 10%.
  """
  def now_capital(sources, now \\ DateTime.utc_now()) do
    fallback = Keyword.get(settings(), :now, 12_000) * 1.0

    {value, source, note, warnings} =
      case Map.get(sources, :trading_risk) do
        {:ok, %{value: v, currency: cur}} when cur in ["USD", nil] ->
          {v, :trading_risk, nil, []}

        {:ok, %{value: v, currency: cur, usd_rate: rate} = nl}
        when is_number(rate) and rate > 0 ->
          usd = v * rate

          {usd, :trading_risk,
           "net liquidation #{round(v)} #{cur} × #{rate} USD/#{cur} = #{round(usd)} USD" <>
             as_of_text(nl[:fx_as_of]), stale_fx(nl[:fx_as_of], cur, now)}

        {:ok, %{value: v, currency: cur}} ->
          {fallback, :setting, nil,
           [
             "net liquidation is #{round(v)} #{cur}; trading_risk has no #{cur} to USD rate, so the " <>
               "Now setting (#{round(fallback)} USD) is used"
           ]}

        _ ->
          {fallback, :setting, nil, ["trading_risk is down: using the Now setting"]}
      end

    equity =
      case limits(sources) do
        {:ok, %{account_equity: e}} when is_number(e) -> e
        _ -> nil
      end

    warnings =
      if equity && abs(equity - value) / value > @equity_gap_warn,
        do:
          warnings ++
            [
              "trading_live account_equity is #{round(equity)} USD, more than #{round(@equity_gap_warn * 100)}% from Now (#{round(value)})"
            ],
        else: warnings

    %{value: value, currency: "USD", source: source, note: note, warnings: warnings}
  end

  defp as_of_text(at) when is_binary(at), do: " (rate as of #{String.slice(at, 0, 10)})"
  defp as_of_text(_), do: ""

  defp stale_fx(at, cur, now) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, t, _} ->
        days = DateTime.diff(now, t, :day)

        if days > @fx_stale_days,
          do: ["the #{cur} to USD rate is #{days} days old (from trading_risk)"],
          else: []

      _ ->
        []
    end
  end

  defp stale_fx(_, _, _), do: []

  def target_capital, do: Keyword.get(settings(), :target, 100_000) * 1.0

  @doc "trading_live's limits as read, or `{:error, reason}`."
  def limits(sources, overrides \\ nil)

  def limits(sources, nil), do: base_limits(sources)

  def limits(sources, overrides) do
    with {:ok, base} <- base_limits(sources), do: {:ok, with_overrides(base, overrides)}
  end

  @doc """
  Apply what-if overrides: `%{risk_per_trade: f, max_open_risk: f,
  max_gross_notional: f, buckets: %{name => %{max_open_risk: f,
  max_gross_notional: f}}}`, fractions of capital. A nil or missing value
  keeps trading_live's.
  """
  def with_overrides(limits, overrides) when is_map(overrides) do
    top =
      for k <- [:risk_per_trade, :max_open_risk, :max_gross_notional],
          v = overrides[k],
          is_number(v),
          into: %{},
          do: {k, v * 1.0}

    buckets =
      for b <- limits[:buckets] || [] do
        o = get_in(overrides, [:buckets, b.name]) || %{}

        Enum.reduce([:max_open_risk, :max_gross_notional], b, fn k, acc ->
          if is_number(o[k]), do: Map.put(acc, k, o[k] * 1.0), else: acc
        end)
      end

    limits |> Map.merge(top) |> Map.put(:buckets, buckets)
  end

  def with_overrides(limits, _), do: limits

  # --- inputs ---------------------------------------------------------

  defp base_limits(sources) do
    case Map.get(sources, :trading_live) do
      {:ok, %{limits: %{risk_per_trade: rpt} = limits}} when is_number(rpt) -> {:ok, limits}
      {:ok, _} -> {:error, "trading_live returned no risk-per-trade limit"}
      _ -> {:error, "trading_live is down: no limits to size against"}
    end
  end

  @doc """
  What a levels choice admits: `{live levels kept, paper actions}`.
  `:strong` (the default) is Strong only; `:exploratory` adds Leaning
  live rows and paper strategies on watch.
  """
  def admits(:exploratory), do: {[:strong, :leaning], [:candidate, :watch]}
  def admits(_strong), do: {[:strong], [:candidate]}

  @doc "A levels choice from outside input; anything but \"exploratory\" is `:strong`."
  def parse_levels("exploratory"), do: :exploratory
  def parse_levels(_), do: :strong

  defp profiles(sources, plan, levels, limits) do
    {allowed, paper_actions} = admits(levels)
    live_records = live_records_by_id(sources)

    live =
      for row <- plan.live || [], row.action == :keep, row.level in allowed do
        rec = Map.get(live_records, row.record.version_id, row.record)
        closes = live_sample(Plan.evidence_closes(rec), plan.live_fills)
        exposures = Map.get(limits[:strategy_exposures] || %{}, rec.version_id, [])
        # The level shown is the plan's decision level (which can rest on
        # the paper record while live is below the floor); dollars use the
        # live record's own R, the unit its trades are measured in.
        rec |> Profile.from_live(closes, row.live_cell, exposures) |> Map.put(:level, row.level)
      end

    paper =
      for row <- plan.candidates, row.action in paper_actions do
        Profile.unavailable(
          row.record,
          row.cell,
          "#{row.record.app} serves no closed trades with size and dollars at risk yet " <>
            "(see SOURCE_CONTRACTS gaps): can't be sized"
        )
      end

    live ++ paper
  end

  defp live_records_by_id(sources) do
    case Map.get(sources, :trading_live) do
      {:ok, %{records: recs}} -> Map.new(recs, &{&1.version_id, &1})
      _ -> %{}
    end
  end

  defp live_sample(closes, :real), do: Enum.reject(closes, & &1.simulated?)
  defp live_sample(closes, _), do: closes

  defp unlock_capital(now, id) do
    case Enum.find(now.no_fit, &(&1.profile.version_id == id)) do
      %{min_capital: c} -> c
      nil -> nil
    end
  end
end
