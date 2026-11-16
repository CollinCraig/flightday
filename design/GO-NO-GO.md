# Go / No-Go: the morning briefing verdict (FE-D7)

*Design lead, 14 November 2026. Binding for FD-W6 / FD-A8 (RENAME-PLAN follow-ups), FE-W13 / FE-A11 where they render
checks, and the Concept frames.*

- **Voice:** BRAND §2.1 (Go/No-Go row).
- **Test vectors:** [`../fixtures/go-no-go/cases.json`](../fixtures/go-no-go/cases.json). Web and Apple must produce
  identical `verdict` and `text` for every case.

## 1. What it is

The verdict is one line at the top of the morning briefing. It says whether anything changes the morning.

- It is never decoration and never "Go" by default.
- It is never a judgement of the whole day, or of the person.
- When the checks aren't complete, there's **no verdict**.

**Where it shows:**
- the morning briefing, both after the alarm and on demand;
- between wake − 10 min and 12:00 local;
- on every screen that shows the briefing, plus the Watch briefing glance.

**Where it never shows:** at night, in Ambient, or as a sound or notification.

**Per-screen setting** (`screen/prefs`): "Show Go/No-Go", on by default.

## 2. Inputs and how fresh they must be

| # | Input | Required when | Fresh when |
|---|---|---|---|
| I1 | Home Assistant connection | always | connected, or disconnected for less than 120 s |
| I2 | Current weather (any source in the `weather` role, including Open-Meteo) | always | `as_of` ≤ 90 min (the existing rule) |
| I3 | Hourly forecast | always | ≤ 6 h |
| I4 | Weather alerts | an alert source exists (an HA weather or alert integration that provides alerts, or the hub) | ≤ 30 min |
| I5 | Today's calendar (`wake_rule_calendars`) | the role isn't empty | ≤ 30 min |
| I6 | House checks (`model.checks`) | the `house_check` integration is on | live through `flightday/subscribe`, so fresh while I1 is |

**If an input has no source at all**, the line doesn't claim it was checked. The briefing's detail row lists what was
checked: "Checked: weather, calendar, house · Not checked: weather alerts (no source)".

## 3. Blockers (No-Go)

When several blockers apply, the first one in this order is shown, then ` · +N more`.

| # | Blocker | Rule | Text |
|---|---|---|---|
| B1 | Home Assistant offline | I1 not fresh | `No-Go: Home Assistant offline · retrying` |
| B2 | Severe weather | An alert with `severity` of `severe` or `extreme` that overlaps [now, now + 3 h] | `No-Go: {event, lower-case} until {ends}` |
| B3 | A morning problem | A check with `status: problem` and `morning: true` (INTEGRATIONS §4.3), for example a door left open or a leak | `No-Go: {title}` |
| B4 | Overslept an event | A **timed** event on `wake_rule_calendars` that started before the original wake time (`alarm_id`) and hasn't ended yet. On a quiet launch, other people's `private_sources` are ignored, as for the deadline | `No-Go: {summary} started {start}` |

Rain, heat, traffic and to-dos are **not** blockers. They are information, and they belong in the facts (§4) or elsewhere in
the briefing.

## 4. The verdict

Precedence is No-Go, then Incomplete, then Go.

| Verdict | When | Text |
|---|---|---|
| `no_go` | Any blocker | §3 text, then ` · +N more` if there are more blockers, then ` · checks incomplete` if a required input is also stale |
| `incomplete` | No blocker, but a required input is stale or missing | `Checks incomplete · {first stale input} as of {time}`, or `Checks incomplete · no {input}` when it never arrived. Inputs are taken in I-number order, and named `weather`, `forecast`, `weather alerts`, `calendar` |
| `go` | Every required input fresh, no blocker | `Go. {fact 1} · {fact 2}` |

**The Go facts.** At most two, in this order:
1. **Weather**, from the hourly forecast. An hour is **wet** when its probability is at least 40 % or its precipitation is at
   least 0.1 mm. The first matching rule wins:
   - `Rain now, {band}` when the current hour is wet;
   - `Rain from {time}, {band}` when the next wet hour starts within 3 h;
   - `Dry until {time}` when the next wet hour is later today;
   - `Dry all day` when no hour before 23:59 is wet.

   `{band}` comes from the shared 15-minute bands applied to the hour's precipitation ÷ 4: light below 1 mm, moderate
   1–4 mm, heavy above 4 mm. When the hour has a probability but no amount, the band is light.
2. **The first event:** `first event {time}`, the next timed event on `agenda_calendars` today. When there's none, `nothing
   on the calendar`.

**Formatting:**
- Times use the screen's `time_format`: 12h as `9:30 AM`, 24h as `09:30`. In `both` mode the verdict line uses the primary format only.
- The verdict line has no theme words beyond "Go" and "No-Go".
- No exclamation marks.

**Colour** follows PARITY R2.4 semantics, using the theme's own tokens: Go is green, No-Go is red (hold), Incomplete is
caution yellow.

## 5. Examples

| Morning | Line |
|---|---|
| Fresh, dry, first event 9:30 | `Go. Dry until 6:00 PM · first event 9:30 AM` |
| Fresh, rain soon | `Go. Rain from 8:00 AM, light · first event 9:30 AM` (hourly resolution) |
| Severe alert | `No-Go: severe thunderstorm warning until 9:00 AM` |
| Weather stale | `Checks incomplete · weather as of 6:10 AM` |
| HA down | `No-Go: Home Assistant offline · retrying` |
| Overslept | `No-Go: Team sync started 6:30 AM` |
| Door left open (check, morning) | `No-Go: Back door open` |

## 6. Test vectors

`fixtures/go-no-go/cases.json`. Each case gives `now`, `time_format`, `wake` (the original wake), and the inputs
(`connected_since_loss_s`, `weather`, `forecast`, `alerts`, `calendar`, `checks`, `crew`). It expects `{verdict, text}`.
FD-W6 and FD-A8 run all of them in their test suites. A new rule needs a new case first.
`fixtures/_tools/go-no-go-reference.mjs` is a non-normative evaluator, written from this file. It matches all 21 cases.
