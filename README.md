# trading_portfolio

Advisory, read-only. Each trading day before the open it answers:

1. Should anything that is live now change?
2. Which strategies, from any source app, suit today's regime?
3. With $X of capital, which would I run together, and at what size?

It never places an order, promotes, activates or resizes anything, and
never writes to another app. See `docs/DESIGN_REVIEW.md` for the rules and
decisions, `docs/SOURCE_CONTRACTS.md` for what each source supplies and
the gaps, and `DESIGN.md` for the UI.

## Run

Runs on **m6-mini**, alongside trading_hub (`trading_hub@m6-mini.local`).

```bash
mix setup
iex --name trading_portfolio@m6-mini.local -S mix phx.server   # :4011
```

The `--name` is required: without it the node isn't distributed and can't
join the cluster. After boot, `TradingPortfolio.HubLink` connects to the hub
(`:hub_node`, override with `HUB_NODE`) and retries until it can; `/status`
reports `node_alive`, `hub_node` and `hub_connected`. Check with
`epmd -names` (should list `trading_portfolio`).

The plan page is at http://localhost:4011/ (rules at `/rules`).

If the page renders unstyled (Times font, white background),
`/assets/css/app.css` was never built: macOS kills the Tailwind 4.3.0
binary because its downloaded signature is invalid (`mix tailwind` exits
137). Re-sign it locally, as trading_micro's copy is, then rebuild:

```bash
codesign --force --sign - _build/tailwind-macos-arm64-4.3.0
mix tailwind trading_portfolio
```

## Schedule

Oban cron, America/New_York, trading days only (weekends and NYSE holidays
are skipped). The dev server must be running for these to happen; a
missed run is flagged at the top of the page, not replayed.

| Time (ET) | What |
|---|---|
| 08:45 | Snapshot every source (`pre_open`). The page shows the plan for the last known label and an alternative for every other label. |
| 09:31-09:45, each minute | Once trading_signal has evaluated today's label: `confirmed`, or `switched` (that label's alternative becomes the plan). At 09:45 without one: `unconfirmed`. |
| 16:15 | Snapshot every source again (`post_close`), for the track record. |

## Source tokens (read-only)

Mint a token with read scopes only on each app's `/settings` page, then
export:

| Env var | Scope to grant |
|---|---|
| `TRADING_SYSTEM_API_TOKEN` | `strategies:read` |
| `TRADING_OPTIONS_SIM_API_TOKEN` | `strategies:read` |
| `TRADING_PAIRS_API_TOKEN` | `api:read` |
| `TRADING_LIVE_MCP_TOKEN` | `mcp:read` |
| `TRADING_SIGNAL_MCP_TOKEN` | `mcp:read` |
| `TRADING_RISK_MCP_TOKEN` | `mcp:read` |

URLs default to localhost ports and can be overridden with
`<APP>_API_URL` / `<APP>_MCP_URL` (for example, for the SSH tunnel to the
old Mac mini).

## Use

```bash
mix portfolio.snapshot                    # read every source, store, print today's plan
mix portfolio.snapshot --regime calm|up   # the alternative for another label
mix portfolio.capital                     # capital view at Now and Target, plus presets
mix portfolio.capital --levels exploratory --live-fills real
mix portfolio.token "claude code"         # a read-only token for this app's /mcp
```

MCP (all tools read-only, `mcp:read`): `get_rules`, `get_source_health`,
`get_plan`, `get_capital_plan` (Now, Target and presets; simulated from past
results).

```bash
claude mcp add --transport http trading-portfolio http://localhost:4011/mcp \
  --header "Authorization: Bearer <token>"
```
