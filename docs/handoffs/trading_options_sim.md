# Handoff prompt for trading_options_sim

Paste into a Claude Code session in `trading_options_sim/`.

---

A new read-only app, `trading_portfolio`, uses `GET
/api/v1/versions/:id/regime_edge` and `GET /api/v1/versions`. Additive
changes, please:

1. **regime_edge: match trading_system's field names.** Return the
   unadjusted `lcb95` (z = 1.645) *and* `lcb95_adjusted` (Bonferroni,
   what `lcb95` holds today), `sd_session_r` per bucket, and every
   labelled bucket with `meets_floor` (today buckets below the floor are
   omitted). Renaming `lcb95` changes its meaning, so either bump a
   `schema_version` or add the new fields alongside it and leave `lcb95`
   as is for one release.
2. **Runs (`GET /api/v1/runs`, `list_sim_runs`): serialize
   `risk_at_entry`, `quantity`, `multiplier` (MCP too), `is_churn` and
   `excluded_reason`.** They exist in the schema.
3. **Version JSON: add the strategy `name`**, plus `parent_version_id`
   and `source_trading_system_version_id`.

Keep the `strategies:read` / `runs:read` scopes. Add serializer tests.
