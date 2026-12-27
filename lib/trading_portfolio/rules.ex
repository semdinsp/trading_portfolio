defmodule TradingPortfolio.Rules do
  @moduledoc """
  The eligibility rules, fixed in code and versioned. Every stored
  suggestion carries `version/0` and `fingerprint/0`, so a plan can always
  be traced to the exact thresholds that produced it.

  Changing any value in `params/0` changes `fingerprint/0`;
  `TradingPortfolio.RulesTest` pins the fingerprint, so a threshold edit
  without a version bump fails the build. Never relax a rule to fill the
  page: "no changes" and "nothing fits" are normal answers.
  """

  @version "2026-12-26.1"

  @params %{
    # A cell (version x entry regime) needs both before it can be anything
    # other than Thin.
    min_closes: 20,
    min_sessions: 10,
    # Blend each regime mean with the version's overall session mean, as
    # if the overall mean were worth this many sessions. (Called
    # shrink_prior_sessions before rules v2026-12-26.1; same value.)
    blend_prior_sessions: 10,
    # lcb95_adjusted: one-sided bound at alpha, Bonferroni-corrected over
    # the record's labelled regimes that meet the floor (trading_system's
    # regime_edge definition, so paper and live figures are one statistic).
    lcb_alpha: 0.05,
    lcb_correction: :bonferroni_over_regimes,
    # "Turns negative without its best N sessions" fragility flag.
    fragility_drop_best: 3,
    # Paper stages that may be screened at all. Discovery never is.
    paper_stages: [:quarantine, :promoted],
    # A source and trading_live disagreeing on sign, each with at least
    # this many closes in the regime, caps the version at Thin.
    sign_conflict_min_closes: 20,
    # Regime labels written before these dates were backfilled from the
    # session's own end-of-day label (regime_source "backfilled"), not
    # observed at entry. A report whose window starts earlier mixes them
    # into its entry buckets, so its cells are capped at Thin.
    entry_labels_live_from: %{trading_system: ~D[2026-09-06]},
    # Paper positive but live negative in the regime, with at least this
    # many live closes: shown as diverging at any sample size, and never
    # "keep" (live is not confirming paper). Above the sample floor the
    # sign-conflict cap (Thin) applies as well.
    divergence_min_live_closes: 5
  }

  @descriptions %{
    min_closes: "Closed trades a strategy needs in a regime before it can be anything but Thin.",
    min_sessions:
      "Sessions with a close a strategy needs in a regime before it can be anything but Thin.",
    blend_prior_sessions:
      "The blended mean mixes a regime's mean with the strategy's mean across all regimes. " <>
        "The overall mean counts as this many sessions, so a regime with few sessions leans on the overall mean.",
    lcb_alpha:
      "Significance level for the lower confidence bound (0.05 = 95% one-sided). Strong needs the bound above 0.",
    lcb_correction:
      "The bound is widened for the number of regimes tested (Bonferroni), the same way trading_system computes it.",
    fragility_drop_best:
      "Marked fragile when the blended mean turns negative without this many best sessions.",
    paper_stages: "Paper stages that are screened for candidates and watch. Discovery never is.",
    sign_conflict_min_closes:
      "When paper and trading_live disagree on sign, each with at least this many closes in the regime, the strategy is capped at Thin.",
    entry_labels_live_from:
      "Regime labels before this date were filled in from the session's closing label, not seen at entry. " <>
        "Evidence whose window starts earlier is capped at Thin.",
    divergence_min_live_closes:
      "Paper positive but live negative in the regime, with at least this many live closes: shown as diverging and never 'keep'."
  }

  @doc "A plain-language description of each threshold, for the rules page and MCP."
  def descriptions, do: @descriptions

  @doc "The rules version stored with every suggestion."
  def version, do: @version

  @doc "Every threshold, as a map."
  def params, do: @params

  @doc "Fetch one threshold."
  def get(key), do: Map.fetch!(@params, key)

  @doc """
  SHA-256 (hex, first 16 chars) of the parameters. Stored beside
  `version/0` so an edited-but-unbumped rule set is detectable.
  """
  def fingerprint do
    :crypto.hash(:sha256, :erlang.term_to_binary(@params |> Enum.sort()))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc """
  The suggestion for a cell, from where the version runs and its evidence
  level. `nil` means "no suggestion, not listed".

      | | Strong | Leaning | Thin | Negative |
      | Live now | keep | keep | (none) | consider pausing |
      | On paper | candidate | watch | (not listed) | (not listed) |
  """
  @spec action(:live | :paper, :strong | :leaning | :thin | :negative) ::
          :keep | :consider_pausing | :candidate | :watch | nil
  def action(:live, :strong), do: :keep
  def action(:live, :leaning), do: :keep
  def action(:live, :thin), do: nil
  def action(:live, :negative), do: :consider_pausing
  def action(:paper, :strong), do: :candidate
  def action(:paper, :leaning), do: :watch
  def action(:paper, :thin), do: nil
  def action(:paper, :negative), do: nil
end
