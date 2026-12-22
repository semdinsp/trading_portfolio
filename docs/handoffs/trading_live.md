# Handoff prompt for trading_live

Paste into a Claude Code session in `trading_live/`.

---

A new read-only app, `trading_portfolio` (:4011), reads trading_live over
MCP to judge strategies by **entry** regime, averaged by session. It
builds that from `list_trades`, joining each closing fill to its opening
fill via `entry_fill_id`. Three small, additive changes would remove its
workarounds. Please don't change existing fields; bump
`MCP.PayloadVersion` for each tool you touch.

1. **`list_trades`: add `is_churn`** (from `LiveFill.is_churn`) to every
   row. Today the consumer can't exclude churn closes, which your own
   `PerformanceMetrics` excludes by default.
2. **`list_trades`: on a closing fill, add `entry_regime_label`,
   `entry_price` and `entry_risk_at_entry`**, copied from the opening fill
   that `entry_fill_id` points to (nil if there is no link). This saves the
   consumer a join that breaks when the opening fill is on another page.
3. **`list_strategies` and `get_allocation_state`: include `source_app`**
   (`LiveStrategy.source_app`) and an `active` boolean
   (`is_nil(settings.deactivated_at)`). Today both are only available from
   `get_expectancy_by_regime_all` rows, so a strategy without rows has
   unknown activity, and `live` stays true after a deactivation (a
   drawdown kill included), which reads as still running. Please add
   `active` to `get_expectancy_by_regime_all`'s `strategies_without_rows`
   entries too.

Optional: a `since` (date) argument on `list_trades`, so a daily reader
doesn't re-page full history within the 5 s tool budget.

Add tests asserting the new keys are always present (nil, not omitted).
