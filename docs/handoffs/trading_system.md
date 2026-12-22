# Handoff prompt for trading_system

Paste into a Claude Code session in `trading_system/`.

---

A new read-only app, `trading_portfolio`, uses `GET
/api/v1/versions/:id/regime_edge` for evidence (no change needed there).
To size strategies from real trades, it needs closed runs with these
fields. Please make these additive changes to `GET /api/v1/runs` (or add
`GET /api/v1/versions/:id/closed_runs`, whichever fits better):

1. Serialize **`symbol`** (from the strategy target), **`regime_label`**
   (the entry label already on `StrategyRun.regime_label`) and
   **`multiplier`** (1 for stock).
2. Allow **`status=closed`** and filtering by `strategy_version_id`
   *without* `deploy_batch`, with `since`/`until` on `entry_at` (not
   `inserted_at`).
3. Keep `risk_at_entry`, `realized_pnl_gross`, `realized_pnl_net`,
   `is_churn`, `entry_at`, `exit_at`, `entry_price`, `qty` and `direction`
   as they are.

Same scope (`runs:read`). Add a serializer test for the new keys.

**Also (higher priority): entry-only regime evidence.** `regime_edge`
buckets runs by `regime_label` whatever their `regime_source`, so a
version with runs before 2026-09-06 mixes backfilled labels (the
session's end-of-day label) into its "entry" buckets. trading_portfolio
currently caps every such report at Thin. Please add a
`regime_source=live` query parameter to `GET
/api/v1/versions/:id/regime_edge` (default unchanged) that computes the
report from runs with `regime_source == "live"` only, and echo the filter
in the response (`"regime_source": "live"`), so the consumer can tell a
filtered report from an unfiltered one. Add a test with one backfilled and
one live run in the same bucket.
