# Design review: `trading_portfolio` prompt (2026-12-21)

Review of `trading_portfolio_prompt.md` before building, against the code
of the six source apps. It covers what the prompt leaves open, what the
sources can actually supply, and the decisions taken in phase 1. Every
decision below is in code (`TradingPortfolio.Rules` and
`TradingPortfolio.Evidence.Eligibility`) and can be reversed by bumping the
rules version.

## Verdict

The design is sound. Its central idea is right: separate *eligibility*
(evidence) from *fit* (capital), so that more capital cannot make a
strategy eligible. In phase 1 that separation is structural:
`Eligibility` and `Plan` take no capital argument at all.

Three things in the prompt were underspecified enough to change results.
They are now pinned (see Decisions, items 1-3). The largest risk is not
in the design. It is in the data: **only trading_live can supply
individual closes with an entry label**. The paper apps supply
entry-labelled *aggregates*, so for them the fragility check and the
capital view's overlap replay can't be computed yet (see
`SOURCE_CONTRACTS.md`).

## Decisions

1. **`lcb95_adjusted` means trading_system's statistic.** The prompt uses
   the name without defining it. trading_system's `regime_edge` defines it
   as the regime's mean session R minus `z_adj * sd / sqrt(n)`, where
   `z_adj = Φ⁻¹(1 − 0.05/k)` and k is the number of labelled regimes
   meeting the floor (Bonferroni). trading_options_sim and trading_pairs
   compute the same bound but call it `lcb95`. This app takes the adjusted
   bound as reported, and computes the identical statistic from
   trading_live's trades (`Eligibility.z_adjusted/1`, rounded the same way
   as `Trading.regime_edge_z/1`). The bound is on the *raw* regime mean;
   shrinkage applies to the mean used for Leaning/Negative and for dollars.
   Strong also requires the blended mean to be > 0.
2. **The floor is per cell** (version × entry regime): 20 closes and 10
   sessions *in that regime*. A version can be Strong in one regime and
   Thin in another.
3. **A session's value is the mean net R of its closes.** "Averaged by
   session" could also mean the session's *sum*. The mean keeps E(R) in
   per-trade units ("E(R) in its own app's units", as the capital view
   requires), and it is what all three paper apps' `mean_session_r` is.
   Trades per session are carried separately for the dollar conversion in
   phase 2.
4. **Live and paper records of one version.** Both are shown and never
   pooled. The decision uses the paper record's level until the live
   record meets the floor, then the more conservative of the two
   (Strong > Leaning > Negative). A sign disagreement with 20+ closes on
   both sides caps both at Thin first. Confirmed 2026-12-21, with two
   additions: the plan shows **Paper, Live and Combined** separately for
   every live strategy (Combined is the decision, not a merged mean), and
   **paper positive / live negative is never "keep"** once live has 5
   closes in the regime, at any sample size below the floor (rules
   v2026-12-21.3, `divergence_min_live_closes`). Live evidence uses all
   fills by default, with a Real fills toggle (`live_fills`).
5. **"Promoted" is `test_portfolio`.** All three paper apps use
   `discovery | quarantine | test_portfolio | retired`. Screened stages are
   quarantine and test_portfolio.
6. **The fragility flag is unavailable for paper apps.** It needs
   per-session values, and the paper apps return aggregates. Such cells
   show `fragile: unknown`, never `false`.
7. **"Could pass by luck"** is `0.05 × cells with a full sample`. Each
   source corrects for multiple regimes *within* a version, but nothing
   corrects for screening many versions. That number is shown next to the
   count of Strong results.
8. **trading_live evidence uses all its fills, live and simulated**
   (`list_trades live: "all"`). Both are the trading_live record of that
   version. Its `live?` flag (from `list_strategies`) decides "live now"
   versus "on paper". *Please confirm*, or restrict evidence to real
   fills.
9. **Session date is the America/New_York date of entry** for
   trading_live. trading_system and trading_options_sim cluster by the UTC
   entry date, and trading_pairs by exchange trading date. These agree for
   regular-hours entries and can split an evening entry. This is noted,
   not corrected: we use what each source reports.
10. **Rules are versioned and fingerprinted.** `Rules.version/0` and a
    SHA-256 fingerprint of the thresholds are stored with every snapshot.
    A test pins the fingerprint, so a threshold edit without a version bump
    fails the build.
11. **Backfilled labels are not entry evidence** (from the pre-landing
    review). Labels stamped after the fact from the session's end-of-day
    label are the closing label in disguise. trading_live closes use only
    `regime_source: "live"` labels; trading_system reports whose window
    starts before 2026-09-06 are capped at Thin (rules v2026-12-21.2).
12. **A missing source is never "no change".** A live strategy whose
    paper source app is down gets no suggestion, with the reason. If
    trading_live is down, live-now and changes are unknown (`null`) and a
    warning says paper candidates may already be live. A stale regime
    label (over 4 days before the snapshot) and a snapshot over 24 hours
    old are flagged.

## Read-only, enforced three ways

- **Outbound.** `Sources.ReadOnly` allowlists every MCP tool and REST path
  this app may call. The clients refuse anything else before building a
  request, and `RestClient` exposes only `get/3`. This matters: in
  trading_live and trading_signal, read tools declare no scope, and the
  transport admits any valid token. Our allowlist is the guard.
- **Inbound.** This app's tokens have only `api:read` and `mcp:read`
  scopes, because no write scope exists. Every MCP tool requires
  `mcp:read`. Every route is GET apart from the MCP transport and
  `/status`.
- **Storage.** Snapshots are append-only, enforced by a Postgres trigger
  that refuses UPDATE.

`test/trading_portfolio/read_only_test.exs` fails if any of these breaks.
It already caught one gap during the build: `fork_version` was not
recognised as a write.

## Risks to watch

- **Sample size versus the 20-session test.** With 22 of 56 closing labels
  changing between 2026-10-01 and 2026-12-21, a regime cell gains about
  one session every 6-9 trading days. Many cells will stay Thin for
  months. "Nothing fits" is likely to be the common answer early on, and
  that is the correct answer.
- **Screening luck.** With roughly 100 paper versions × 9 regimes, there
  could be dozens of full-sample cells, and 5% of them pass by luck. Read
  the Strong list against the "could pass by luck" number every day.
- **Currency.** Net liquidation comes from IBKR in the account's base
  currency (CAD). Resolved 2026-12-22: trading_risk's `get_account_equity`
  returns the base currency's USD rate, and Now is converted with it.
- **trading_live `account_equity`** is an operator setting, not net
  liquidation. The prompt's >10% divergence warning will fire today
  ($7,000 against roughly $12k).
- **trading_pairs' dev server** was returning a 500 CompileError during
  the audit; its node needs a restart.

## Phase 1 scope as built

Clients (MCP and REST, allowlisted), normalisers, append-only snapshots,
the eligibility engine, the plan builder for one label plus every
alternative label, and a read-only MCP server (`get_rules`,
`get_source_health`, `get_plan`). Pure functions are tested with fixtures
shaped from each source's serializer. The plan page and schedule are
phase 3; capital is phase 2.

## Phase 2: capital engine decisions

1. **Eligibility is an input.** `Capital` considers only the plan's live
   rows suggested `keep` and its paper candidates (plus `watch` in
   exploratory mode), at the plan's levels. A test builds every preset and
   checks no level differs from the plan's.
2. **Dollars come from the record's own R.** Expected net dollars per
   session = (blended mean R + historical cost in R) x dollars at risk at
   the simulated size x closes per session in the regime, minus the
   round-trip IBKR cost at that size (`TradingCore.Costs.IBKR`). The lower
   bound uses `lcb95_adjusted` the same way. R never leaves its app.
3. **Sizing** takes the fewest units allowed by risk per trade, open risk,
   gross notional and the strategy's bucket caps (trading_live's
   percentages applied at the simulated capital), capped at 5x the largest
   traded size; above the largest traded size: "fills untested". A
   strategy that can't take one unit names the blocking limit and the
   capital it needs (the prompt's $2,157 contract case is a test).
4. **Ranking** is lower-bound dollars per dollar of peak capital, where
   peak capital is from the strategy's own trades that really overlapped.
5. **One bet** = same symbol family and same market side. The side is
   trading_live's own exposure (direction x beta, so a long put is
   short-market); broad US index products are one family, so SPY and QQQ
   puts are one bet. A bet's members share one per-trade risk cap.
6. **Set limits** (open risk, gross notional, bucket caps) are checked on
   the peak of the set's real overlapping trades, not on averages. A
   strategy that doesn't raise expected dollars per dollar of the set's
   worst session is skipped with that reason. Unused capital is idle.
7. **Now** is trading_risk's net liquidation in USD. A CAD figure is
   converted with the rate trading_risk's `get_account_equity` returns
   (its Polygon cache or latest snapshot, never a fresh guess); the page
   shows the sum under the Now box and warns when the rate is more than
   4 days old. With no rate, the Now setting is used and a warning says
   so. trading_live `account_equity`
   more than 10% away from Now is warned.
8. **Paper candidates can't be sized yet.** No paper app serves closed
   trades with size and dollars at risk; they are listed under "can't
   size" with the reason, never estimated. Closing that needs the
   trading_system, trading_options_sim and trading_pairs handoffs.
9. **Simulated trading_live strategies count as running** (decided
   2026-12-22). Every active trading_live strategy is in the "live now"
   section and can be sized, whether it trades real money (`mode: live`)
   or simulated fills (`mode: simulated`); the mode is shown on every row
   and in the capital set. Only a deactivation takes a strategy out.

## Phase 3: page and schedule decisions

1. **Oban cron, America/New_York, like trading_system and
   trading_options_sim.** 08:45 snapshot (`pre_open`), each minute 09:31 to
   09:45 the regime check, 16:15 a `post_close` snapshot for phase 4's
   track record. Cron runs Monday to Friday; each step also skips NYSE
   holidays itself (`TradingCore.MarketHours.holiday?/2`). The schedule
   only runs while the dev server is up; a missed 08:45 run is not
   replayed, it is flagged on the page ("no snapshot yet today").
2. **The regime check is its own append-only table**, one row per
   session: `confirmed`, `switched` or `unconfirmed`. It is never a new
   snapshot: the plan for the confirmed label is the 08:45 snapshot's
   alternative, built from the same data. Only a label trading_signal
   evaluated for today's session after 09:30 counts; the last-session
   fallback, yesterday's label, or a pre-open evaluation never confirm.
3. **The page computes, it never fetches.** Everything comes from stored
   snapshots through the pure `Plan` and `Capital` modules (all nine
   labels' plans build in about 26 ms on real data), so a page view can't
   load another app or reuse old data silently. The schedule broadcasts
   on PubSub and open pages reload.
4. **Controls are what-ifs, never saved:** live fills, evidence level,
   Now and compare capital (presets set the compare column; Target by
   default), limit percentages including bucket caps, and which
   label's plan to view. A viewed alternative is marked as such.
5. **Changes since yesterday** compares today's plan with the same
   label's plan from the latest snapshot of an earlier New York date, by
   full version_id (level or suggestion changed, new, no longer listed).
   A rules-version change between the two is called out, because a
   difference may come from the rules rather than new results.
6. **Track record is a placeholder marked unproven** until phase 4
   (done: see below).
7. **No sign-in on the page**, like the sibling dev apps; it shows only
   data this app already reads with read-only tokens, and no control on
   it can change anything outside the page.

## Phase 4: track record and morning alert decisions

1. **Two append-only tables**, one row per session each: `stored_plans`
   (written at 08:45: the morning label's plan, rules version and
   fingerprint, and the capital set at Now, Target and every preset) and
   `session_results` (written once after measuring). Triggers refuse
   UPDATE and foreign keys restrict deletes, so neither can be edited. No
   plan is stored from a snapshot taken at or after 09:30 ET (enforced
   in `TrackRecord.plan_attrs/3`): a missed 08:45 means no result for
   that session, never a plan built with hindsight. A day with no plan
   (no regime label, or after the open) gets a short alert saying so.
2. **The judged plan is the 08:45 one**, even when the label switches at
   09:31-09:45. The switch is shown and alerted, but judging the plan the
   app could make before the open is the honest test.
3. **One currency: the same dollars at risk per trade.** Each trade counts
   as its net R x (Now capital x trading_live's risk-per-trade limit), for
   all four results. The question is whether the app picks the right
   strategies; comparing the plan at its own sizes with trading_live's
   one-contract sizes would mostly measure size. Dollars at the plan's
   own sizes (after costs) and trading_live's actual dollars are stored
   beside it for reference, not judged.
4. **Measured at the next session's close.** In the snapshot on
   2026-12-22, 819 of 827 trading_live trades closed the same day, but 8
   were held 1 to 13 days, and trades belong to the session they were
   entered in (as in every evidence count). Measuring the same afternoon
   would lose those for good; one session later loses almost none. Today
   is shown as provisional, computed on the page and never stored.
5. **Only trading_live can be measured.** The paper apps serve
   aggregates, not trades, so eligible paper candidates are named in the
   notes as not measured instead of being estimated.
6. **Not counted:** a plan built while trading_live was down (nothing
   could be sized) is stored and measured but left out of the 20 and the
   totals, with the reason shown. trading_live down at 16:15 leaves the
   session for the next close.
7. **"Unproven" until 20 counted sessions and ahead of all three in
   total**, as the brief asks. Each shortfall is named (sessions so far,
   or which alternative it is not ahead of, and by how much). When the
   Now set holds every eligible strategy, following the plan and
   everything eligible are identical; that is not "ahead", and the
   reason says they are identical rather than showing a $0 shortfall.
   "Actually live" includes trading_live's simulated fills, consistent
   with decision 9 above (simulated strategies count as running).
8. **Morning alert through `notifier`,** Telegram only (`:info`), via this
   app's Oban `notifications` queue, like the other apps' notifier setup
   but using Oban since this app has it. It sends the label, running
   strategies (with consider-pausing ones by name and full version_id),
   the Now capital set with full version_ids, paper candidate count and
   the verdict. A failed send is logged and never fails the snapshot.
   A second alert is sent only when the label switches after the open.
