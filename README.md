# trading_portfolio

Advisory, read-only. Each trading day before the open it answers:

1. Should anything that is live now change?
2. Which strategies, from any source app, suit today's regime?
3. With $X of capital, which would I run together, and at what size? (phase 2)

It never places an order, promotes, activates or resizes anything, and
never writes to another app. See `docs/DESIGN_REVIEW.md` for the rules and
decisions, `docs/SOURCE_CONTRACTS.md` for what each source supplies and
the gaps, and `DESIGN.md` for the UI.

## Run

```bash
mix setup
iex --name trading_portfolio@Scotts-Mac-mini.local -S mix phx.server   # :4011
```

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

`mix portfolio.capital [--levels exploratory] [--live-fills real] [--json]`
takes a snapshot the same way and prints the capital view at Now and
Target, what changes between them, and the table across presets
(simulated from past results). The MCP tool `get_capital_plan` serves the
same from the latest snapshot.
mix portfolio.snapshot --regime calm|up   # the alternative for another label
mix portfolio.token "claude code"         # a read-only token for this app's /mcp
```

MCP (all tools read-only, `mcp:read`): `get_rules`, `get_source_health`,
`get_plan`.

```bash
claude mcp add --transport http trading-portfolio http://localhost:4011/mcp \
  --header "Authorization: Bearer <token>"
```
