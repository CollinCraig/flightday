# Theme lexicon: the space words, ruled (the maintainer's request, 14 November 2026)

*Design lead. This extends BRAND §2.1 (mission vocabulary) and replaces it wherever the two differ. It's binding for UI copy
in both apps, the docs, the site and the HA entity friendly names. Apply it with CHANGELOG entries (AGENTS.md).*

The maintainer wants more of the space theme, like **Crew**. This file picks the winners. Every word below has to pass the six rules
in §1. The rulings are in §2, the full lexicon in §3, and the exact changes per surface in §5.

## 1. Rules

1. **Plain first, theme second** (BRAND §2). Every themed word carries a **plain subtitle** wherever it appears, apart from
   the long-established words in §3.1 that are already plain in context, such as Snooze or I'm up.
2. **Settings are literal.** A Settings row must be understood without the theme. A themed word can appear in Settings only
   with its plain subtitle on the same row. Crew is the one maintainer-approved exception: it's a heading, with the subtitle
   "People who live here".
3. **Accessibility labels are always plain.** VoiceOver and TalkBack read the plain meaning: "Snooze", "Turn off today's
   alarm", "Sleep and wake history".
4. **Honesty labels beat theme.** Real, Sample data, Concept, AI-made, "as of", errors and Go/No-Go reasons are never
   themed.
5. **Night is quiet.** No theme words in the Night area, the night overlay, or anything shown while sleep mode is on.
   Labels and values only.
6. **No clash with the sister learning product.** It owns *academy*, *training*, *cadet* and *lesson*. The shared words
   *mission* and *base* stay allowed but rare.
7. **One word, one meaning.** A themed word can't mean two things in Flight Day. Most of the collisions in §2 come down to
   this rule.
8. **At most one mission word per line** (BRAND §2).

## 2. Rulings on the candidates

| Candidate | Ruling | Why |
|---|---|---|
| Home view → **Mission Control** | ✗ in the UI. The site may use "mission control" once in prose | The five area names (Home · Space · House · Night · Status) are navigation, and navigation is literal (rule 2). Two names for one tab would also confuse |
| Each screen → **Station** | ✗ | "Station" already means a weather station, a radio station and the ISS in our own Space area (rule 7). "Screen" is literal and is used across pairing and the HA devices |
| Flight Day Hub → **Ground Station** | ✗ | wallhub was renamed Flight Day Hub this week. A second name for an optional component costs more than it adds |
| Snooze → **Hold** | ✗ | Collisions: v2's `launch_alarm_hold` alias, the Developer hold and the Comfort hold (rule 7). And the half-asleep button must say **Snooze**. The snoozed status keeps "Snoozed · liftoff 7:57 AM" |
| Alarm off before liftoff → **Scrub** | ✓ **kept as it is** | It already exists with exactly this meaning: alarm off for today, back to night (wake v2). The button shows **Scrub** with the subtitle "Alarm off today"; the a11y label is "Turn off today's alarm" |
| The alarm firing → **Liftoff** | ✓ kept | Already the glossary word (BRAND §2.1) |
| Morning briefing → **Pre-flight briefing** | ✗ | "Briefing" already carries the theme. Adding "Pre-flight" makes two mission words in one label (rule 8) |
| The day's calendar → **Flight Plan** | ✗ | **Flight Plan** is the AI-made plan for the day (the brand vocabulary), rule 7. Calendar sections stay **Today** and **Tomorrow** |
| Weather → **Launch weather** | ✗ | Collision: launch weather already means the pad forecast for a rocket launch, in Space and Flight Director |
| House check → **Go / No-Go poll** | ✗ | Go/No-Go is the morning verdict (GO-NO-GO.md), rule 7 |
| House check → **Systems check** (the design lead's alternative) | ✓ **adopted** | Its plain meaning survives, it's one mission word, and it collides with nothing. Subtitle: "What needs attention at home". The id `house_check` doesn't change |
| Severity → **Nominal / Caution / Warning** | ◐ **Caution and Warning adopted**, Nominal rejected | Caution and Warning are plain English and echo the master caution and warning lights. They replace "attention" and "problem" on check labels. "Nominal" is jargon, and "All systems nominal" is the "all systems go" cliché BRAND rules out. The empty state stays plain: "Nothing needs you" |
| Error report → **Anomaly report** | ✗ | Diagnostics live in Settings (rule 2) and are an honesty surface (rule 4). It stays **Diagnostics** / "Send a problem report" |
| Goodnight → **Landing** | ✗ | Goodnight is shipped, it's in the Siri phrase "Flight Day goodnight", and it's the HA service `flightday.goodnight`. Landing would also clash with Back to bed. The evening summary keeps **Debrief** |
| Night screen → **Night Ops** | ✗ | Rule 5: the night stays free of theme |
| Smart Comfort → **Cabin climate** or **Life support** | ◐ **Cabin climate adopted as the House card heading only.** Life support rejected | "Life support offline" would alarm people (rule 4). Cabin climate is friendly, and "climate" stays plain. The integration keeps its name, **Smart Comfort**, with the **Comfort schedule** beside it |
| Integrations → **Modules** | ✗ in the UI | The maintainer's own framing is "integrations". Integrations stays the people-facing name, and `modules` stays the wire key (INTEGRATIONS §1) |
| Roborock → **the Rover** | ✗ | Collision with real Mars rovers in our own Space area and news (rule 7). The card says **Robot vacuum** |
| Away mode → **Away mission** | Reserved: not now | There's no away feature yet. If one ships, decide then; "mission" is a shared word |
| Guests → **Visitors** | Reserved: not now | There's no guest feature yet. "Visitors" is plain enough to adopt then |
| Sleep/wake history → **Flight Log** | ✓ **adopted** | No collision, plain subtitle "Your last 7 mornings", and the a11y label is "Sleep and wake history" |
| Changelog → **Mission Log** | ✓ **adopted** for the page title | The site's `/changelog` page and the in-app "What's new" page are titled **Mission Log**, with the subtitle "What's new in each release". The Settings row stays "What's new" (rule 2) |
| Onboarding → **Pre-launch checklist** | ✓ **adopted** as the progress header only | "Pre-launch checklist · 3 of 7" sits above the step. Step titles stay plain (ONBOARDING §6). S1's promise doesn't change |
| Standalone (no HA) → **Solo flight** | ✓ **adopted** as the mode name | Shown as "Solo flight · this device only, no Home Assistant". The S2 button stays literal ("Continue without Home Assistant"); the a11y label is "Standalone mode" |
| Notices → **Comms** | ✓ **adopted** for the notices list | Subtitle "Notices from Flight Day and your integrations". Individual notices stay plain. Error copy is never "comms" (rule 4) |
| **Quindar tone** for notices | ✓ **adopted**, opt-in | §4.1 |
| **Launch anniversary** line in the briefing | ✓ **adopted**, part of Space | §4.2 |

## 3. The lexicon

### 3.1 In use (unchanged)

T-minus / T-plus · Liftoff · Countdown · Snooze ("Snoozed · liftoff …") · I'm up · Scrub (alarm off today) · Launch now ·
Back to bed · Goodnight · Briefing · Go / No-Go (the morning verdict only) · Telemetry (heading of the room readings) ·
Debrief (the evening summary) · Flight Plan (the AI plan only) · Flight Director (the pre-stream launch screen) · Crew /
crew member (the people who live here) · Labs.

### 3.2 New, from this ruling

| Word | Means | Where | Plain subtitle | a11y label |
|---|---|---|---|---|
| **Systems check** | The house-check integration: what needs attention | Home card, the briefing line, Settings → Integrations row (with its subtitle) | What needs attention at home | House check |
| **Caution** / **Warning** | Check severity (`attention` / `problem`) | Check rows and chips | — (both are plain) | Needs attention / Problem |
| **Cabin climate** | The thermostat and comfort card heading | House area card heading | Smart Comfort · {summary}, or "Thermostat" when comfort is off | Climate |
| **Flight Log** | The 7-morning sleep and wake history | Status → Sleep page title | Your last 7 mornings | Sleep and wake history |
| **Mission Log** | The changelog page | flightday.app/changelog; the in-app What's new page | What's new in each release | What's new |
| **Pre-launch checklist** | The onboarding progress header | Above S2–S7 | Step {i} of {n} | Setup, step {i} of {n} |
| **Solo flight** | Standalone mode (D22) | S8 for standalone; Settings → Connection | This device only, no Home Assistant | Standalone mode |
| **Comms** | The notices list | Status → Comms; the Home notices dot opens it | Notices from Flight Day and your integrations | Notices |

### 3.3 Never themed

- Settings rows without a subtitle.
- Permission prompts and system dialogs.
- Errors.
- Honesty labels.
- The Night area and overlay.
- Store screenshot captions that describe a feature (BRAND store subtitle rules apply).
- HA entity ids and every API field.

## 4. Sounds and the anniversary line

### 4.1 Quindar tone (opt-in)

The "Quindar tone" is the Apollo-era radio beep. Flight Day uses it as an optional cue before a **non-urgent notice**: a
Comms item, or a line posted by an integration.
- **Off by default.** Settings → Sounds → Notice sound: **Off** · **Quindar tone**, with the subtitle "The Apollo radio beep
  before notices. Never at night".
- **Never** while sleep mode is on, never on bedroom-area screens, never during a countdown or the alarm, and never for an
  error.
- **The sound:** synthesised by us, not a recording, so there are no licensing questions. A 250 ms 2525 Hz tone at the start
  of the notice. Gentle level: −18 dBFS peak.

### 4.2 "On this day" (launch anniversaries)

One line in the morning briefing's Space section, shown only when the Space integration is on. Copy: `On this day in 1969:
Apollo 12 launched`.
- **Source:** a bundled, curated dataset of launch anniversaries. Each entry has a date, a year, a vehicle or mission, and a
  public source URL (NASA history, or Launch Library's past launches). Never generated, and never AI-made (no-fake-data rule).
  The briefing credits it in small text: "Source: NASA history".
- **Limits:** at most one line a day. Skipped when there's no entry for the date. Not shown at night.
- **The dataset** lives with the web assets and is shared by both apps. FE-W and FE-A each add a ticket to curate the first
  365 entries, every one with a source.

## 5. Changes per surface

**There are no API, schema, event or entity-id changes.** Every wire name stays literal:
- `house_check`, `modules`, `people`, `crew_<day>`;
- `launch_state` values (`snoozed`, `scrubbed`…);
- `flightday.goodnight`, and every other `flightday.*` service.

HA entity **friendly names** stay literal (rule 2: HA's UI is a settings surface). The two exceptions:
- the per-day crew selects are named "Crew Monday" and so on;
- the integration's device page shows the module **"Systems check"**, with "house check" in its description.

### 5.1 Web (panel, TV, browser) and Apple

Both read the same copy deck (ONBOARDING §6 keys, plus these):

| Key | Before | After | Subtitle / a11y |
|---|---|---|---|
| `integrations.house_check.name` | House check | **Systems check** | sub "What needs attention at home" · a11y "House check" |
| `checks.severity.attention` | Attention | **Caution** | a11y "Needs attention" |
| `checks.severity.problem` | Problem | **Warning** | a11y "Problem" |
| `checks.empty` | (none) | Nothing needs you | — |
| `briefing.checks_count` | {n} things need you | Systems check · {n} need you | a11y "{n} things need attention" |
| `house.climate.heading` | Thermostat / Climate | **Cabin climate** | sub "Smart Comfort · {summary}" or "Thermostat" · a11y "Climate" |
| `status.sleep.title` | Sleep / Last 7 mornings | **Flight Log** | sub "Your last 7 mornings" · a11y "Sleep and wake history" |
| `about.whats_new.page_title` | What's new | **Mission Log** | sub "What's new in each release". The Settings row `about.whats_new.row` stays "What's new" |
| `onboarding.progress` | (none) | **Pre-launch checklist** · Step {i} of {n} | a11y "Setup, step {i} of {n}" |
| `connection.mode.standalone` | Standalone | **Solo flight** | sub "This device only, no Home Assistant" · a11y "Standalone mode" |
| `s8.title_standalone` | Done. Next liftoff {day} {time} · on this device | Done. Next liftoff {day} {time} · Solo flight | — |
| `notices.title` | Notices | **Comms** | sub "Notices from Flight Day and your integrations" · a11y "Notices" |
| `alarm.scrub.subtitle` | (none) | Alarm off today | a11y "Turn off today's alarm" |
| `settings.sounds.notice` | (none) | Notice sound: Off · Quindar tone | sub "The Apollo radio beep before notices. Never at night" |
| `briefing.on_this_day` | (none) | On this day in {year}: {event} | credit "Source: {source}" |

**Apple:**
- same keys in `Localizable.xcstrings`;
- SF Symbols for the checks: `exclamationmark.triangle` (Warning) and `exclamationmark.circle` (Caution);
- the Siri phrases don't change ("Flight Day goodnight", "Next launch in Flight Day").

### 5.2 Docs (user docs, INTEGRATIONS, ONBOARDING)

- **"House check"** becomes **"Systems check"** in people-facing prose. The id `house_check` keeps its literal name in code
  blocks.
- **"attention" / "problem"** become **Caution / Warning** in people-facing severity names. The service values stay
  `attention` / `problem` (INTEGRATIONS §4.3 shows both).
- **Glossary:** a new **"Words we use"** page in the docs. It's §3 with the plain meanings, so the theme is always one tap
  from its explanation.

### 5.3 Site (Website & launch)

- `/changelog` becomes **Mission Log** in the title and heading, with the subtitle "What's new in each release".
- Features and INTEGRATIONS pages say **Systems check**.
- Standalone is described as **"Solo flight: works without Home Assistant on one device"**.
- "Mission control" may appear once in home-page prose. It's never a nav item.
- The Quindar tone and "On this day" are future features. Show them as **Concept** until they're built.
