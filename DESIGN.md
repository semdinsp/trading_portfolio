# Design System — "Dark Pool" Terminal

Trading Portfolio reuses the "Dark Pool" theme defined for Trading
Dashboard verbatim (`../trading_dashboard/DESIGN.md` is the canonical
source of truth for the rationale), the same way `trading_signal` and
`trading_backtest` do, so every app in the `ibkrpubsub` system reads as one
terminal. This file is a pointer, the shared rules in short, and the notes
specific to this app. If the two drift, treat Trading Dashboard's copy as
authoritative and port changes here.

`assets/css/app.css` is `trading_signal`'s file with only the `@source`
path changed; the `dark_pool` theme block is byte-identical to every
sibling's. `TradingCore.UI.Tokens` owns any badge colour that two apps
must agree on (e.g. lifecycle stages); use it rather than a local copy.

## Shared rules (short form)

- **One dark theme**, hardcoded: `data-theme="dark_pool"` in
  `root.html.heex`. No light theme, no toggle.
- **Two fonts.** `Oswald` for words (headings, nav, labels, badges),
  uppercase with wide tracking. `JetBrains Mono` (`.font-data`) for every
  number, timestamp, id and payload.
- **Colour from theme tokens only** (`primary` amber, `info` cyan,
  `success` green, `error` red, `warning` amber; `base-100/200/300` darkest
  is 300). `--color-long` / `--color-short` for trade direction, never
  conflated with gain/loss.
- **Hard edges, borders not shadows.** No `rounded-lg`, no `shadow-*`.
  Grouped cells use the `gap-px bg-base-300` seam.
- **Badges are bordered rectangles**: `px-1.5 py-0.5 border text-[11px]
  uppercase tracking-wide`, border and text coloured together.
- **Motion only for liveness** (`.signal-dot`, `.row-flash`).
- **One navbar**, `Layouts.trading_navbar/1`: square mark, `Trading://`
  wordmark.

## What is specific to this app

This is an advisory screen read once before the open, not a live monitor.
Its job is to make three things impossible to misread.

### 1. Nothing here changes anything

The navbar's right-hand slot, where siblings show a hub connection
indicator, permanently shows an `Advisory · read-only` chip in `info`
cyan. Never put a button on this app that sounds like an action on another
system ("Activate", "Pause", "Promote", "Resize"). Suggestions are text:
`keep`, `consider pausing`, `candidate`, `watch`. A capital control
recalculates the page only; label any what-if field "not saved".

### 2. Evidence levels have fixed colours

| Level | Badge classes | Meaning |
|---|---|---|
| Strong | `border-success/40 text-success bg-success/10` | full sample, `lcb95_adjusted > 0` |
| Leaning | `border-info/40 text-info bg-info/10`, plus a muted `exploratory` suffix wherever it is offered for capital | full sample, blended mean > 0 |
| Thin | `border-base-content/20 text-base-content/50` | not enough evidence, or capped |
| Negative | `border-error/40 text-error bg-error/10` | full sample, blended mean <= 0 |

Leaning is deliberately cyan, not amber: amber (`primary`/`warning`) means
"needs your attention" in this workspace, and a Leaning strategy needs
none. A `fragile` flag (turns negative without its best 3 sessions) is a
`warning` badge next to the level, never a replacement for it.

The Alternatives by regime panel ends with a legend
(`PortfolioComponents.level_legend/1`) that says what each level, the
`fragile` flag and the `exploratory` suffix mean, with thresholds read
from `Rules`, so the numbers on the page always match the rules in use.

Actions use the same shape: `keep` success, `consider pausing` error,
`candidate` success outline, `watch` info outline. "No suggestion" renders
as a muted `—`, never as an empty cell.

### 3. Words that are reserved

- **Never use "edge"** as a label, badge or heading. It is reserved for
  positive realised performance. Source fields named `regime_edge` are
  shown as "regime evidence".
- Every capital figure is labelled **"simulated from past results"** and is
  never annualised.
- E(R) always carries its app's unit (`stop distance`, `premium at risk`,
  `stop % of gross`). R is never compared, ranked or averaged across apps:
  no column of R values mixes apps. Cross-app ranking is in dollars only.
- Every strategy row shows its **full `version_id`** (`font-data`,
  `text-[11px]`, selectable, not truncated) and its source app.
  Every displayed version_id has a copy button beside it
  (`PortfolioComponents.copy_id/1`): Heroicons `document-duplicate`,
  briefly a green `check` once copied. It copies to the clipboard only;
  promoting happens in the source app, never from here.

### Page order

Source health → today's plan → capital view → alternatives by regime →
changes since yesterday → track record. Source health is first because a
missing source changes how everything under it should be read: a source
that is down or stale renders as an `error` bordered strip naming the
source and what is missing, above the plan, never as a footnote.

The strip says when it was true ("was down at 10:10 ET"), the header says
when the next snapshot is due, and **Check now** beside it asks for one: a
`primary` bordered button, disabled and reading "Checking…" until the new
snapshot arrives. It reads the source apps and changes nothing in them.

### Returns are coloured by sign

Every return figure (mean, blended mean and lower bound in R, E(R),
expected and lower-bound dollars per session, worst sessions) goes
through `PortfolioComponents.signed/1`: `success` above zero, `error`
below, muted at zero or with no value. This is gain and loss only;
trade direction keeps `--color-long` / `--color-short`. A DIVERGING row's
live figures stay `error` whatever their sign (below). Counts, capital,
sizes and risk budgets are not returns and stay uncoloured.

### Mean, blended and E(R)

- **mean**: the average net R (after costs) per session in that regime.
  Each session's value is the mean R of its closes.
- **blended**: that mean pulled toward the strategy's mean across all
  regimes, `(n × regime + 10 × overall) / (n + 10)` with n = sessions in
  the regime. It is the figure levels and dollars use. The page label
  is "blended", and so is the code (`blended_mean`) and the MCP JSON
  (`blended_mean_r` in both `get_plan` and `get_capital_plan`; until
  2026-12-23 these were `shrunk_mean_r` and `expected_r`).
  The weight of the overall mean is the rule `blend_prior_sessions`
  (10; named `shrink_prior_sessions` before rules v2026-12-26.1).
- **E(R)**: the blended mean, shown in the capital view as the expected
  R per trade.

### Track record

The last section. Its badge is `unproven` (`warning`) until 20 counted
sessions in which following the plan is ahead of all three alternatives;
then `ahead of all three` (`success`). It never says the plan "works" or
is better in general. Totals and each session's figures are returns, so they use
`signed`. Today's row is tagged `provisional` (`info`) until it's stored
after the next session's close; a session that isn't counted is muted
and tagged `not counted` with its reason. The page always says that
every trade counts at the same dollars at risk.

Under it, **Plan variants** scores several plans the same way every
session, best total first: everything running, pause Negative, skip
off-regime, Strong + Leaning today, Strong today, nothing on. The top
row carries `leading` (`info`), never a success colour, and the header
says a leader means nothing before 20 sessions. A variant an older
stored plan can't score shows `n/a`, and those sessions are left out of
the ranking (the header counts them).

### Paper · Live · Combined

Every live strategy row shows three columns, in this order: **Paper** (its
source version's record), **Live** (its trading_live record) and
**Combined** (the level and suggestion drawn from both). Paper and Live
are never merged into one mean, because R units differ across apps;
Combined is the decision, and its column states the rule in `font-data`
on hover. When paper is positive and live is negative, the row carries a
`warning` bordered **DIVERGING** badge and the live figure is shown in
`error`, whatever the sample size; such a row never shows "keep".

### Source health tiles

Each source tile names what it supplied to the snapshot (`358 on paper`,
`19 running`, `normal|up`, `$8,396 (CAD)`), not "ok": data in the tile
shows the source is up without relying on red/green. A source that is up
but supplied nothing (`0 on paper`) is `warning`. A down source says
`DOWN` in `error`, and its strip above the tiles names what is missing and
why.

### Regime fit and Today

trading_live runs every active strategy in every regime: its gate has
not checked regime since 2026-10-17. So the running table says, per
strategy, whether today's label is one its evidence supports:

- `fits today` (`info`): Strong or Leaning in today's label.
- `off-regime` (`warning`): Strong or Leaning only in other labels,
  listed underneath as "for …". It is running on a day its evidence
  doesn't cover.
- `unproven` (muted): Strong or Leaning in no label yet.

"Strong or Leaning" uses the same combined paper/live level as the
Combined column, for each of the nine labels. **Today** is the closes
entered in today's NY session, in the fill sample the toggle picks, as
of the snapshot's time (every 15 minutes while the market is open, then
16:15). The line above the table
totals both for everything running. **Plan P&L**, above that line, is the
net dollars of only the plan's strategies: those running and fitting the
label in the pre-open snapshot, judged on all fills whatever the toggle
says. Membership is fixed before the open so a strategy that loses or is
switched off during the day keeps its loss in the figure. Paper and live
fills are shown separately, never added; before the open it says "no
trades yet" rather than $0.00. During the session, levels, suggestions
and the capital set stay on the 08:45 evidence; they take in the day's
trades from the 16:15 snapshot. Neither changes the suggestion; off-regime pausing is one
of the plan variants the track record scores.

### Real fills / All fills toggle

The Live now section header carries a two-state toggle, **All fills** |
**Real fills**, as a bordered segmented control (hard edges, `font-data`,
the active segment in `primary`). All fills (real + simulated
trading_live fills) is the default because it is the larger sample; Real
fills recomputes every live level from broker fills only. The toggle
changes only trading_live evidence, never paper records, and the current
choice is printed beside every live level ("all fills" / "real fills") so
a screenshot can't be misread. It maps to `live_fills` on `get_plan`.

### Empty states are answers

"No changes" and "Nothing fits" are normal results. They use the shared
empty-state shape (30%-opacity icon in `primary`, uppercase heading, muted
`font-data` subtext), but the heading states the answer ("No changes
suggested for normal|up") rather than an absence ("No data").

### Now and Target

Capital is shown as two columns side by side, **Now** and **Target**, with
identical row order so differences line up. A strategy that only fits at
Target shows the capital at which it starts to fit, in `font-data`.

### Today's label

Under the plan header, one strip says where the label came from: `info`
for the morning's last known label or a confirmed one, `warning` for
`switched` (naming the 08:45 label and the new one) or `unconfirmed` at
09:45. Viewing another label's plan from Alternatives puts an `info`
strip, "Viewing the alternative for …", above everything in the plan,
with a way back. Alternatives list every other label in one table with
the same counts, so the nine plans can be scanned side by side.

### What-if controls

Capital fields, presets, the evidence level and limit percentages
recalculate the page only and sit next to a muted "not saved". Limits
show trading_live's value beside each field as the placeholder; a blank
field keeps it. Once any limit is edited, the Limits heading says "what-if
edits applied" so a screenshot can't pass for trading_live's own limits.

## When adding a new screen

1. Wrap in `Layouts.app`.
2. Headings and labels: `Oswald`, uppercase, tracking-wide.
3. Any number, id, timestamp or regime label: `font-data`.
4. Evidence level or action: the badge classes above, nothing else.
5. New colour need: extend the `dark_pool` theme block (and tell the other
   apps), never inline a hex.
6. No rounded corners, no shadows, borders only.
7. Nothing that looks like a command to another app.
