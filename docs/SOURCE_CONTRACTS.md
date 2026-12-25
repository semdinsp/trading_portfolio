# Source contracts (verified against sibling code, 2026-12-21)

All calls are reads, allowlisted in `TradingPortfolio.Sources.ReadOnly`.
Base URLs are in `config/config.exs` and can be overridden by env vars
(`<APP>_API_URL`, `<APP>_MCP_URL`, `<APP>_API_TOKEN`, `<APP>_MCP_TOKEN`).
Tokens are rows in each app's own database, created on that app's
`/settings` page with read scopes only.

| App | Address | Calls used | Token scopes to mint |
|---|---|---|---|
| trading_system | REST :4005 (`ApiEndpoint`) | `GET /api/v1/versions/metrics?lifecycle_stage=`, `GET /api/v1/versions/:id/regime_edge` | `strategies:read` |
| trading_options_sim | REST :4013 (set by `PORT`; dev.exs says 4008) | `GET /api/v1/versions?stage=`, `GET /api/v1/versions/:id/regime_edge` | `strategies:read` |
| trading_pairs | REST :4009 | `GET /api/v1/strategies?stage=`, `GET /api/v1/versions/:id/regime_edge` | `api:read` |
| trading_live | MCP :4007/mcp | `list_strategies`, `get_expectancy_by_regime_all`, `list_trades`, `get_allocation_state` | `mcp:read` |
| trading_signal | MCP :4006/mcp | `get_current_regime`; with no live label, `list_regime_transitions` (label after the last change), then `list_regime_sessions` (last closing label) | `mcp:read` |
| trading_risk | MCP :4001/mcp | `get_pnl_now` (`get_net_liquidation_history` allowlisted) | `mcp:read` |

trading_system, trading_pairs and trading_risk run on the old Mac mini
behind an SSH tunnel to localhost. A dropped tunnel shows up as
`unreachable`, which this app reports as source down.

## Regime evidence (`/versions/:id/regime_edge`)

All three paper apps bucket closes by **entry** label (`label_basis:
"entry"`), use net R, and cluster by session. The normaliser refuses any
other `label_basis`.

| | trading_system | trading_options_sim | trading_pairs |
|---|---|---|---|
| R | net P&L / stop distance × qty | net P&L / premium at risk (`r_denominator`) | return % / stop % (net of commissions, not borrow) |
| Churn excluded | yes | yes (plus `excluded_reason`) | no churn concept |
| Session | UTC entry date | UTC entry date | exchange trading date |
| Adjusted bound | `lcb95_adjusted` (plus raw `lcb95`) | `lcb95` (already adjusted) | `lcb95` (already adjusted) |
| `sd_session_r` | yes | overall only | no (backed out from the bound) |
| Buckets below floor | listed | omitted | omitted |

## Closed trades (needed for the capital view and fragility)

| Field | trading_live `list_trades` | trading_system `/runs` | trading_options_sim `/runs` | trading_pairs `/strategies/:id/runs` |
|---|---|---|---|---|
| entry / exit time | yes (`entered_at`, `filled_at`) | yes | yes | yes |
| symbol | yes | **no** | yes | per leg |
| side | strategy `direction` (fill has BUY/SELL) | version `direction` | `direction` | `direction` |
| quantity | yes | `qty` | **no** | per leg |
| multiplier | yes (null for stock) | **no** | REST only | n/a |
| entry price | opening fill (join `entry_fill_id`) | yes | yes | per leg |
| dollars at risk | opening fill `risk_at_entry` | `risk_at_entry` | **no** | **no** (derivable) |
| gross / net P&L | yes | yes | yes | yes |
| entry regime | opening fill `regime_label` | **no** (in schema, not serialized) | `context.regime_label` | **no** (in schema, not serialized) |
| churn flag | **no** | `is_churn` | **no** | n/a |

**Only trading_live can supply every field today**, after joining each
closing fill to its opening fill. The paper apps' evidence comes from
their aggregate `regime_edge`, which is correct for eligibility. Their
trades can't feed the capital view's overlap replay or the fragility
check until the gaps are closed (handoff prompts in `docs/handoffs/`).

## Gaps (stated, not guessed around)

1. **trading_live `list_trades` has no `is_churn`.** Live evidence
   currently includes churn closes. Its own regime table is ex-churn but
   counts trades, not sessions.
2. **trading_live `list_strategies` has no `source_app`.** It is taken
   from `get_expectancy_by_regime_all` rows and `strategies_without_rows`.
3. **trading_live `list_trades` re-reads the whole history per page**,
   and each tool call has a 5 s server budget. Long histories may time
   out. Paging is capped at 40 × 500 rows here.
4. **trading_system `/runs`** lacks symbol, entry regime and multiplier,
   and needs `deploy_batch`.
5. **trading_options_sim runs** lack `risk_at_entry`, `quantity` and
   `is_churn`. Version JSON has no strategy name.
6. **trading_pairs runs** lack `entry_regime_label` and dollars at risk.
   Its evidence includes every closed run (there is no churn concept), and
   R excludes borrow.
7. **trading_risk exposes no FX rates and no per-currency cash.**
   Net liquidation is IBKR's base-currency value (CAD) for the account
   streaming on the hub only, with no timestamp.
8. **trading_live `account_equity` is a manual setting**, not net
   liquidation.
9. **No paper app exposes `source_version_id` lineage** in its version
   JSON. The join to trading_live runs only one way: trading_live's
   `source_version_id` → the paper app's version id.
10. **Backfilled regime labels.** trading_system (`StrategyRun`, before
    2026-09-06) and trading_live (`LiveFill`, via `mix
    backfill_fill_regime`) stamped old entries with the session's
    end-of-day label, marked `regime_source: "backfilled"`.
    trading_live's `list_trades` exposes `regime_source`, so only `"live"`
    labels are used. trading_system's `regime_edge` mixes both, so any
    report whose window starts before 2026-09-06 is capped at Thin (rule
    `entry_labels_live_from`, rules v2026-12-21.2) until trading_system can
    filter (handoff).
11. **trading_live `list_strategies.live` stays true after deactivation**
    (drawdown kill included). `active` is read from
    `get_expectancy_by_regime_all` rows; a strategy with no rows has
    unknown activity and gets no suggestion.
12. **Paged lists.** trading_options_sim clamps `limit` to 100 and both it
    and trading_system return `total_count`: versions are paged by
    `offset`, and a missing `total_count` or a page cap fails the source.
