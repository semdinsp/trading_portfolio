defmodule Mix.Tasks.Portfolio.Snapshot do
  @shortdoc "Read every source once, store the snapshot, print the plan"
  @moduledoc """
  Reads every source (read-only), stores the result as a `manual`
  snapshot, and prints the plan for the current regime label (or
  `--regime`). Sources that fail are printed as down; nothing older is
  substituted.

      mix portfolio.snapshot
      mix portfolio.snapshot --regime normal|up --json
      mix portfolio.snapshot --live-fills real   # broker fills only (default: all)
  """
  use Mix.Task

  alias TradingPortfolio.{Plan, PlanJSON, Snapshots}
  alias TradingPortfolio.Sources.Fetcher

  @impl true
  def run(args) do
    {opts, _} =
      OptionParser.parse!(args, strict: [regime: :string, json: :boolean, live_fills: :string])

    live_fills =
      case opts[:live_fills] || "all" do
        "all" -> :all
        "real" -> :real
        other -> Mix.raise("unknown --live-fills #{inspect(other)}; all or real")
      end

    # A typo would otherwise give an all-Thin plan that reads like "nothing fits".
    if opts[:regime] && opts[:regime] not in Plan.labels(),
      do:
        Mix.raise(
          "unknown --regime #{inspect(opts[:regime])}; one of #{Enum.join(Plan.labels(), ", ")}"
        )

    Mix.Task.run("app.start")
    # Per-query SQL debug logs bury the report (snapshot terms are binaries).
    Logger.configure(level: :info)

    {:ok, run} = Snapshots.record(Fetcher.fetch_all(), "manual")
    # As the page: during the session, evidence stays at the 08:45 run's.
    sources = Snapshots.plan_sources(run)

    regime =
      opts[:regime] || run.regime_label ||
        Mix.raise("trading_signal gave no label; pass --regime")

    plan =
      sources
      |> Plan.build(regime, now: run.taken_at, live_fills: live_fills)
      |> PlanJSON.render()

    if opts[:json] do
      Mix.shell().info(Jason.encode!(plan, pretty: true))
    else
      print(plan, run)
    end
  end

  defp print(plan, run) do
    info(
      "snapshot #{run.id} at #{run.taken_at}  rules v#{plan.rules_version} (#{plan.rules_fingerprint})"
    )

    info("trading_live evidence: #{plan.live_fills} fills")
    info("regime #{plan.regime} (session #{plan.regime_session_date || "?"})   (#{plan.label})\n")

    for w <- plan.warnings, do: info("WARNING: " <> w)
    if plan.warnings != [], do: info("")

    info("SOURCE HEALTH")
    for h <- plan.source_health, do: info("  #{pad(h.app, 22)} #{h.status} #{h.error || ""}")

    info("\nRUNNING IN TRADING_LIVE (mode: live = real money, simulated = simulated fills)")

    if is_nil(plan.live_now), do: info("  (unknown: trading_live is down)")

    for r <- plan.live_now || [] do
      info(
        "  #{pad(r.level, 9)} #{pad(r.action || "-", 17)} #{pad(r.mode, 10)} #{r.version_id}  #{r.name}  (src #{r.source_app}/#{r.source_version_id})"
      )

      if r.paper, do: info("      paper    " <> cell(r.paper))
      info("      live     " <> cell(r.live))

      info(
        "      combined #{r.combined.level} -> #{r.combined.action || "no suggestion"}" <>
          if(r.combined.diverging, do: "  [DIVERGING]", else: "")
      )

      for n <- r.notes, do: info("      note: " <> n)
    end

    info("\nPAPER CANDIDATES / WATCH")
    if plan.paper_candidates == [], do: info("  (none)")

    for r <- plan.paper_candidates do
      info("  #{pad(r.level, 9)} #{pad(r.action, 10)} #{r.app} #{r.version_id}  #{r.name}")
      info("      " <> cell(r.evidence))
    end

    info("\nnot listed (thin/negative on paper): #{plan.paper_not_listed}")
    info("screening: #{inspect(plan.screening)}")
  end

  defp info(line), do: Mix.shell().info(line)

  defp cell(c) do
    "#{c.app} #{c.regime}: #{c.closes} closes / #{c.sessions} sessions, mean #{c.regime_mean_r} " <>
      "blended #{c.blended_mean_r} lcb95_adj #{c.lcb95_adjusted} (#{c.r_unit}) #{Enum.join(c.reasons, "; ")}"
  end

  defp pad(x, n), do: x |> to_string() |> String.pad_trailing(n)
end
