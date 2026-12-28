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

The plan page is at http://localhost:4011/ (rules at `/rules`). `/performance` compares every plan (the stored plan, what was actually live, everything eligible, and each plan variant) over the last 30 days and all time, with one row per session.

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
| 08:45 | Snapshot every source (`pre_open`). The page shows the plan for the last known label and an alternative for every other label. That plan is **stored for the track record** (at Now, Target and every preset, with the rules version) and the **morning alert** goes to Telegram. |
| 09:31-09:45, each minute | Once trading_signal has evaluated today's label: `confirmed`, or `switched` (that label's alternative becomes the plan, and an alert says so). At 09:45 without one: `unconfirmed`. |
| 09:45 to the close, every 15 minutes | Snapshot every source (`intraday`), so Plan P&L and today's closes update through the day. Levels, suggestions and capital stay on the 08:45 evidence until 16:15. Stops at 13:00 on early-close days. About 4 MB of snapshots a day; none are deleted. |
| 16:15 | Snapshot every source again (`post_close`), then **measure every earlier session's stored plan** and store its result. |

**Check now** in the Source health panel takes a snapshot on request, any
day, at most one every two minutes. The page shows the last snapshot, so an
app's "was down at 10:10 ET" is about that time; reloading doesn't recheck.

## Track record

Is following the plan worth it? Each session's 08:45 plan is stored and
never edited, then measured once, at the next session's 16:15, so trades
held overnight still count. Until then the page shows today as
provisional. Four results are compared:

- following the plan (the Now capital set);
- what was actually live (every trading_live strategy that traded, real
  and simulated fills, as for running strategies);
- everything eligible, switched on equally;
- nothing on.

Every trade counts at the same dollars at risk (Now capital x
trading_live's risk-per-trade limit), so the comparison is about which
strategies were on, not position size; dollars at the plan's own sizes
are kept beside it. Only trading_live serves trade-level results, so
eligible paper candidates are listed as not measured. The verdict is
**unproven** until 20 counted sessions in which following the plan is
ahead of all three in total. A session whose plan was built while
trading_live was down is stored but not counted. No plan is stored from a
snapshot taken at or after 09:30 ET, and a day with no plan (for example
no regime label at 08:45) is alerted and doesn't count.

### Plan variants

To learn which rule works, several plans are scored side by side every
session, the same way as "actually live" (each strategy's net R that
session x the same dollars at risk):

| Variant | Switches on, from what was running at 08:45 |
|---|---|
| Everything running | all of it (what trading_live does) |
| Pause Negative | all except Negative in today's label |
| Skip off-regime | all except strategies Strong/Leaning only in other labels |
| Strong + Leaning today | only Strong or Leaning in today's label |
| Strong today | only Strong in today's label |
| Nothing on | none |

They are worked out from the stored 08:45 plan and each session's
stored per-strategy results, so nothing extra is stored and a new
variant scores every past session too. Variants are ranked over the
sessions every variant can score (a plan stored before 2026-12-23 has no
regime fit). After 20 sessions the leader is the candidate for the
default rule. `get_track_record` returns the board as `plan_variants`.

## Morning alert

Through the `notifier` library (semdinsp/elixir-notifier), Telegram only,
delivered by this app's Oban (`notifications` queue). Set the same
variables as the other trading apps in `.env`:

| Env var | What |
|---|---|
| `TELEGRAM_BOT_TOKEN` | the bot token |
| `TELEGRAM_CHAT_ID` | the chat to send to |

Without them the alert is skipped with a logged warning; nothing else
changes. Alerts are off in tests.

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
results), `get_track_record` (the verdict, totals and each session's result).

```bash
claude mcp add --transport http trading-portfolio http://localhost:4011/mcp \
  --header "Authorization: Bearer <token>"
```

Every `/mcp` call needs a Bearer token with `mcp:read`; without one the server
answers 401. Create tokens at **Settings** (`/settings`): a new token is copied
to the clipboard and shown once, and can be revoked there. Only its SHA-256
hash is stored. `mix portfolio.token` does the same from the shell.
