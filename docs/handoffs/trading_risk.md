# Handoff prompt for trading_risk

> **Done** (trading_risk PR #108, `get_account_equity`). trading_portfolio
> reads it since 2026-12-22. Kept for the record.

Paste into a Claude Code session in `trading_risk/`.

---

A new read-only app, `trading_portfolio`, reads net liquidation from
`get_pnl_now` to size a portfolio in USD. The account holds CAD, USD and
DKK. Please add a read-only MCP tool, `get_account_equity`, returning:

```json
{
  "account_id": "U…",
  "base_currency": "CAD",
  "net_liquidation": "16234.50",
  "as_of": "2026-12-21T14:00:00Z",
  "cash_by_currency": [{"currency": "USD", "amount": "…"}, …],
  "fx_to_usd": {"CAD": "0.73", "DKK": "0.14", "USD": "1"},
  "fx_as_of": "…"
}
```

Use the rates `PortfolioSnapshotFxRate` / `Polygon.FxRateCache` already
hold; nil, not a guess, when a rate is missing. Today `get_pnl_now` has
no timestamp and no FX, so the consumer can't convert explicitly.
