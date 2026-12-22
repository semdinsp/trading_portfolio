# Handoff prompt for trading_pairs

Paste into a Claude Code session in `trading_pairs/`.

---

A new read-only app, `trading_portfolio`, uses `GET
/api/v1/versions/:id/regime_edge` and `GET /api/v1/strategies?stage=`.
Additive changes, please:

1. **regime_edge: add `sd_session_r` per bucket**, and return
   `lcb95_adjusted` (what `lcb95` holds today, Bonferroni) next to an
   unadjusted `lcb95`, matching trading_system. Include buckets below the
   floor with `meets_floor: false`.
2. **Runs (`/strategies/:id/runs`, `list_runs`): serialize
   `entry_regime_label`** (on `StrategyRun`), **dollars at risk**
   (`entry_gross × stop_loss_pct / 100`) and `units`. Add an `offset`
   or `since` parameter.

Also note: the running dev node was returning a 500 CompileError on
2026-12-21 (config changed under it) and needs a restart.
