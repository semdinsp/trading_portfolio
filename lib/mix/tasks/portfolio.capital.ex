defmodule Mix.Tasks.Portfolio.Capital do
  @shortdoc "Read every source, store a snapshot, print the capital view and preset table"
  @moduledoc """
  Reads every source (read-only), stores a `manual` snapshot, builds the
  plan, then prints the capital view at Now and Target and the table
  across presets. Simulated from past results; writes nothing to any
  other app.

      mix portfolio.capital
      mix portfolio.capital --regime normal|up --levels exploratory --live-fills real
      mix portfolio.capital --json
  """
  use Mix.Task

  alias TradingPortfolio.{Capital, CapitalJSON, Plan, Snapshots}
  alias TradingPortfolio.Sources.Fetcher

  @impl true
  def run(args) do
    {opts, _} =
      OptionParser.parse!(args,
        strict: [regime: :string, levels: :string, live_fills: :string, json: :boolean]
      )

    if opts[:regime] && opts[:regime] not in Plan.labels(),
      do: Mix.raise("unknown --regime #{inspect(opts[:regime])}")

    levels =
      choice(
        opts[:levels],
        %{"strong" => :strong, "exploratory" => :exploratory},
        :strong,
        "--levels"
      )

    live_fills =
      choice(opts[:live_fills], %{"all" => :all, "real" => :real}, :all, "--live-fills")

    Mix.Task.run("app.start")
    # Per-query SQL debug logs bury the report (snapshot terms are binaries).
    Logger.configure(level: :info)

    {:ok, run} = Snapshots.record(Fetcher.fetch_all(), "manual")
    # As the page: during the session, evidence stays at the 08:45 run's.
    sources = Snapshots.plan_sources(run)

    regime =
      opts[:regime] || run.regime_label ||
        Mix.raise("trading_signal gave no label; pass --regime")

    plan = Plan.build(sources, regime, now: run.taken_at, live_fills: live_fills)

    now = Capital.now_capital(sources)
    target = Capital.target_capital()

    with {:ok, now_view} <- Capital.build(sources, plan, now.value, levels: levels),
         {:ok, target_view} <- Capital.build(sources, plan, target, levels: levels),
         {:ok, table} <- Capital.preset_table(sources, plan, levels: levels) do
      out = %{
        snapshot_run_id: run.id,
        source_health: plan.health,
        warnings: plan.warnings ++ now.warnings,
        now:
          Map.merge(CapitalJSON.render(now_view), %{
            capital_source: now.source,
            capital_note: now.note
          }),
        target: CapitalJSON.render(target_view),
        now_to_target: CapitalJSON.compare(Capital.compare(now_view, target_view)),
        presets: table
      }

      if opts[:json], do: info(Jason.encode!(out, pretty: true)), else: print(out)
    else
      {:error, reason} ->
        info("capital view unavailable: #{reason}")
        for h <- plan.health, do: info("  #{pad(h.app, 22)} #{h.status} #{h.error || ""}")
    end
  end

  defp choice(nil, _map, default, _flag), do: default

  defp choice(value, map, _default, flag),
    do:
      Map.get(map, value) ||
        Mix.raise("unknown #{flag} #{inspect(value)}; one of #{Enum.join(Map.keys(map), ", ")}")

  defp print(out) do
    info("snapshot #{out.snapshot_run_id}   (#{out.now.label})")

    info(
      "regime #{out.now.regime}   rules v#{out.now.rules_version}   #{out.now.levels}   live fills: #{out.now.live_fills}\n"
    )

    info("SOURCE HEALTH")
    for h <- out.source_health, do: info("  #{pad(h.app, 22)} #{h.status} #{h.error || ""}")
    for w <- out.warnings, do: info("WARNING: " <> w)

    for {title, v} <- [{"NOW", out.now}, {"TARGET", out.target}] do
      info("\n#{title}  $#{round(v.capital)}")

      if v.set == [], do: info("  nothing fits: all capital idle")

      for s <- v.set do
        info(
          "  #{pad(s.level, 8)} #{s.app} #{s.mode || ""} #{s.version_id}  #{s.name}\n" <>
            "      size #{s.size}#{if s.fills_untested, do: " (fills untested)", else: ""}  " <>
            "capital $#{s.capital_used}  risk $#{s.open_risk}  E(R) #{s.blended_mean_r} (#{s.r_unit})  " <>
            "$/session #{s.expected_usd_per_session} [lower #{s.lower_usd_per_session}]"
        )
      end

      t = v.totals

      info(
        "  totals: used $#{fmt(t.capital_used)}  idle $#{fmt(t.idle_capital)}  " <>
          "open risk $#{fmt(t.peak_open_risk)}  $/session #{fmt(t.expected_per_session)} " <>
          "[lower #{fmt(t.lower_per_session)}]  worst session #{fmt(t.worst_session)}  " <>
          "worst 5 [#{Enum.map_join(t.worst_5_sessions, ", ", &fmt/1)}]"
      )

      for d <- v.did_not_fit,
          do: info("  didn't fit: #{d.version_id} #{d.name}: #{d.reason}#{needs(d)}")

      for d <- v.cannot_size,
          do: info("  can't size: #{d.app} #{d.version_id} #{d.name}: #{d.reason}")
    end

    c = out.now_to_target
    info("\nNOW -> TARGET")

    for a <- c.added,
        do: info("  + #{a.version_id} #{a.name} (fits from $#{a.at_capital || "?"})")

    for d <- c.dropped, do: info("  - #{d.version_id} #{d.name}")

    for g <- c.grown,
        do:
          info(
            "  ^ #{g.version_id} #{g.name}: #{g.units_now} -> #{g.units_target} (next unit at $#{g.next_unit_at_capital})"
          )

    if c.added ++ c.dropped ++ c.grown == [], do: info("  no change")

    info("\nPRESETS")

    info(
      "  #{pad("capital", 10)} #{pad("fits", 5)} #{pad("$/session", 11)} #{pad("worst", 10)} #{pad("idle", 10)} next unlocked"
    )

    for r <- out.presets do
      next =
        if r.next_unlocked,
          do: "#{r.next_unlocked.name} at $#{r.next_unlocked.at_capital}",
          else: "-"

      info(
        "  #{pad(r.capital, 10)} #{pad(r.fits, 5)} #{pad(fmt(r.expected_per_session), 11)} " <>
          "#{pad(fmt(r.worst_session), 10)} #{pad(fmt(r.idle_capital), 10)} #{next}"
      )
    end
  end

  defp needs(%{needs_capital: c}) when is_number(c), do: "; needs $#{c}"
  defp needs(_), do: ""
  defp fmt(x) when is_float(x), do: :erlang.float_to_binary(x, decimals: 2)
  defp fmt(nil), do: "-"
  defp fmt(x), do: to_string(x)
  defp info(line), do: Mix.shell().info(line)
  defp pad(x, n), do: x |> to_string() |> String.pad_trailing(n)
end
