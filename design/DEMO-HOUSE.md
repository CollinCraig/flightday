# The demo house (FE-D3)

*Design lead, 14 November 2026. Binding for FE-W5, FE-A4, FE-W10, FE-S3, FE-S7, FE-L1 and FE-A8. Staging HA (FE-H2) may load
the same data.*

- **Fixture (canonical):** [`../fixtures/demo-house/`](../fixtures/demo-house/). The fixture root and how each consumer copies
  it are in the [canonical fixture directory](../fixtures/demo-house/).
- **Contracts it follows:** roles v1 ([ROLES.md](ROLES.md)), HA API v3 ([HA-API-V3.md](HA-API-V3.md)), integrations
  ([INTEGRATIONS.md](INTEGRATIONS.md)).
- **Checks:** `fixtures/_tools/check-demo-house.mjs` resolves every time token, checks every entity reference, and
  validates the resolved config.

## 1. Principle: a fake Home Assistant, not fake tiles

Demo mode swaps the **transport**, not the UI. A demo transport answers the same websocket and REST calls the apps already
make, plus the Flight Day v3 commands and the hub endpoints, using the fixture. The UI code can't tell demo from real, so the
demo exercises the real code paths.

**Real in the demo:**
- **Space data:** launches, ISS position and passes, crew, news. It's public data, labelled Real (§7).

**Sample in the demo:**
- everything about the house
- the weather (so scenarios are deterministic)
- sleep summaries

**Rules:**
- **Labels:** everything sample carries the Demo label (§6).
- **Writes:** demo mode never writes to a real HA, and never calls a real speaker, light or TV.
- **Network:** the only calls a demo session makes are the public space feeds, and only in `live` mode (§7).

## 2. The household

| | |
|---|---|
| Name | **Demo house**. The location label is "Space Coast" |
| Where | Public coordinates of the Kennedy Space Center Visitor Complex (28.5244, −80.6823), `America/New_York`, US, imperial, 12h. This makes launches show as visible from home |
| Crew (`people`) | **Sam** (has a phone that wakes them on quiet launches) and **Riley** |
| Rooms | Bedroom, Living room, Kitchen, Office, Hallway, Porch (outdoor) |
| Speakers | Bedroom speaker (the sleep and alarm speaker), Kitchen speaker (playing "Morning mix" by Demo Radio) |
| Lights | Bedroom lamp (wake ramp), Bedroom ceiling (on at liftoff), Living room lamp and ceiling, Kitchen, Desk light, Hallway, Porch string lights, Coffee maker plug (in Goodnight's `except` list) |
| Scenes | Movie night, Dinner, Morning |
| Climate | Hallway thermostat in Cool, 73°. Comfort schedule on: Night 70°, Wake 72°, Day 73° from 9:00 AM. Room readings for Bedroom, Living room and Office (Office weight 0.5) |
| Weather | `weather.home` (sample, "Home forecast"), then Open-Meteo. In the demo the forecast comes from scenarios, not from Open-Meteo |
| Calendar | Family, Sam, Riley: Team sync, Dentist, Pick up groceries, Book club, Morning run, Design review, Dinner with friends, Launch watch party, Recycling day (all day) |
| Due | Chores list: Water the plants, Library books due, Pay water bill |
| Countdown | Trip to Yellowstone, 12 days out |
| Vacuum | Robot vacuum with an illustrated floor map |
| Cameras | Front door and Driveway. **Illustrations**, never photos (`stills/*.svg`, each marked "Illustration · demo"). Doorbell event on the front door |
| Security | Home alarm, disarmed |
| TV | Living room TV with a remote and a streaming box (handoff, bring to front) |
| Schedule | Weekdays 6:45 AM armed, crew Everyone, except **Wednesday**, when only Sam wakes (a quiet launch). Weekends 8:30 AM, not armed. Bedtime targets 10:45 PM and 12:30 AM |
| Integrations | §5.1 |

**Content rules for the fixture.** Privacy-guard enforces these.
- Generic first names only.
- No real brands in any visible string (names, models). Manufacturer is "Demo".
- Every media title is invented.
- The sample weather alert says "(sample alert)".
- No AI-written text: AI integrations are `needs_setup` in the demo.
- The Builder desk is off.

### 2.1 Screens, and which one "this device" is

The demo model lists five screens. The device running the demo takes the one that matches its platform
(`manifest.json` → `this_screen`):

| Platform | This screen | Principal it acts as (HA-API-V3 §1) |
|---|---|---|
| Android panel, browser | Kitchen panel (`scr_demowall`) | screen. House control goes through `flightday/control` |
| Google TV, Apple TV | Living room TV (`scr_demotv`) | screen |
| iPad | Bedroom iPad (`scr_demotab`, `control: room`) | user |
| iPhone, Watch | Sam's phone (`scr_demophone`, wakes Sam) | user |
| Mac | Office Mac (`scr_demomac`) | user |

The fake transport answers `flightday/info` with that principal. Screen-principal devices get the redacted model
projection, so the demo also exercises the screen path. Settings in the demo behave as if the person were an admin, and every
change stays in memory.

## 3. Relative time tokens

The fixture contains no absolute dates. Any string that starts with `@` is resolved against the **demo clock** in the home's
time zone when the fixture loads, or when the scenario changes.

**The demo clock** is one of these:
- the real current time;
- `?now=` (web) or `-FDNow` (Apple);
- a scenario's `clock` (`HH:MM` today).

| Token | Resolves to |
|---|---|
| `@now`, `@now-11m`, `@now+20s`, `@now-2h`, `@now-1d` | The demo clock, offset. One signed term per unit (`s m h d`); terms can repeat, for example `@now-1d+2h` |
| `@today HH:MM`, `@tomorrow HH:MM`, `@day+N HH:MM`, `@day-N HH:MM` | That local date and time, as ISO with offset |
| `@today`, `@day+12`, `@day-1` (no time) | A local **date**, `YYYY-MM-DD` |
| `@hour+N` | The top of the current hour plus N hours (forecast rows) |
| `@lastwake`, `@lastwake+8m`, `@lastwake-472m` | The most recent wake time from the fixture schedule that isn't later than the demo clock: today's, if it has passed, else yesterday's |
| `@local:<token>` | Same anchor, formatted as local `YYYY-MM-DDTHH:MM` with no offset (the `alarm_id` style) |
| `@derived` | Computed by the demo engine (§5): `next_liftoff`, the launch object, sun times, and every `model.launch` |
| `@scenario.<path>` | A value from the active scenario, for example `@scenario.weather.nowcast` |

A token that doesn't parse is a fixture bug. The check tool fails on it, and clients log it and show the field as unknown.

## 4. Files

| File | Contents | Served as |
|---|---|---|
| `manifest.json` | Version; the label texts; default scenario; the `this_screen` map; the file list | — |
| `ha.json` | An HA snapshot in websocket shapes (the canonical fixture directory), including the 80 Flight Day integration entities and the per-screen devices. Also `scenes`: what each scene sets | `get_config`, the three registry lists, `get_states`, `get_services` |
| `model.json` | `flightday/model` (admin projection): the roles v1 config plus the derived fields, `integrations`, `lines`, `checks` | `flightday/model` and the `flightday/subscribe` snapshot. Project per §2.1 |
| `calendars.json` | Events per calendar. Timed events and all-day events (`all_day: true`); optional `location` and `travel_min` | `calendar.get_events` responses |
| `todo.json` | Items per list, with `status` and `due` | `todo.get_items` |
| `scenarios.json` | §5.2 | — |
| `hub.json` | Hub responses: `/v1/sleep` (wallhub's real shape), `/v1/weather/nowcast` (from the scenario, with `source: "demo"`). Usage, limits and AI brief are `null` | Hub reads when the model's `hub.url` is `demo://hub` |
| `commands.json` | Responses for the Flight Day read commands in HA-API-V3 §1.4: `media/browse` and `media/favorites` for both speakers (Morning mix, Rain sounds, Dinner jazz, Demo Radio), and `vacuum/rooms` (five rooms, adapter `demo`) | The demo transport fills its per-screen play cache from these, exactly as the integration would |
| `simulation.json` | Timing parameters (§5.3) | — |
| `extensions.json` | **Demo replay** of recorded extension calls: the `register_integration`, `post_line` and `report_check` calls behind the Bin day line and the two checks, each with `at` | Applied at load. The resulting rows must equal `model.json` → `integrations`, `lines`, `checks`, and the check tool verifies that |
| `stills/*.svg` | Camera stills and the vacuum map, as illustrations | `camera_proxy` and image URLs |
| `stills/ORIGINALS.json` | First-party asset record (`flightday.first-party-assets/v1`, added by Apps): each still's SHA-256, size, Apache-2.0 licence and the label "Illustration · demo". It lets the `/demo` build prove every shipped image has a record. Third-party images use PROVENANCE.md instead | — |
| `space/README.md` (+ `space-snapshot.json` once captured) | §7 | — |

## 5. The demo engine

The engine is the fake transport plus a small simulation. FE-W5 builds it in JS and FE-A4 in Swift, from this section. Both
read the same fixture.

### 5.1 Integrations in the demo (Settings → Integrations)

`model.integrations` lists every built-in integration with a status, plus one third-party example:

| Integration | Demo status |
|---|---|
| Launch alarm, Goodnight, Comfort schedule, Weather, Room readings, Space, Cameras, Robot vacuum, Countdowns, House check | On |
| Smart Comfort (Labs), Builder desk, Continue training | Off |
| AI brief, Flight Plan | **Needs setup** ("Choose an AI model in Home Assistant") |
| **Bin day** (external, provider `automation`) | On. It has posted the line "Recycling goes out tonight", shown in the briefing and on Home until 9:00 AM tomorrow. Keep it in the demo: it shows that people can build their own (INTEGRATIONS §4) |

**House check** shows two checks:
1. "Porch string lights are on", with a **Turn off** action.
2. "Robot vacuum filter · Replace in 3 days".

Turning an integration off in the demo hides its tiles, lines and checks at once, and its status changes to Off.

### 5.2 Scenarios

**How to pick one:**
- web `?scenario=<id>`;
- Apple `-FDScenario <id>`;
- Android hook `q='demo=1&scenario=<id>'`;
- in the app: Settings → Demo house → Scene.

The default is `clear`.

| Scenario | Clock | Shows |
|---|---|---|
| `clear` | real time | Sunny 76°, dry next hour, day mode |
| `rain-soon` | real time | Cloudy; rain from about 25 minutes from now, light then moderate. The rain-soon line appears on the weather card, the briefing and Ambient |
| `storm-alert` | 06:30 | A severe thunderstorm warning until 9:00 AM (sample alert), `sleep_mode` on. The briefing's Go/No-Go line reads No-Go (GO-NO-GO.md) |
| `alarm` | 06:41 | A countdown in progress, T−04:00 to 6:45 AM: the dawn scene, the wake light ramping |
| `snoozed` | 06:52 | Snoozed once; relaunch at 6:57 AM |
| `briefing` | 06:53 | Up at 6:50 AM; the morning briefing until Done |
| `night` | 23:30 | Night: lights off, the Bedroom speaker playing Thunderstorm at 20, the comfort schedule at Night |
| `doorbell` | 16:20 | The doorbell rings 20 s after load; a tap-only popup with the front-door illustration |
| `alarm-clock` | 06:41 | **The core with zero devices** (ROLES §5): `config_override` empties every role. A countdown is running, with alarm audio and the dawn on this screen only. Today shows one calendar, weather comes from Open-Meteo, and Settings → Integrations shows each optional integration as "Add …". Use it for App Review, the site's "starts simple" story, and the core golden images |

**How the scenario fields work:**
- `weather` is either an object (current, hourly, daily, nowcast, alerts) or the name of another scenario whose weather it
  reuses.
- `states` overrides entity states.
- `launch` fields merge into the derived launch object.
- `timeline` holds events fired relative to load.
- `config_override` (`alarm-clock` only) replaces `model.config.roles` and `modules`. The engine then recomputes
  `integrations` (statuses), `lists` and the derived launch object, as the integration would. Entities stay in `ha.json`
  but no longer have roles.

### 5.3 Simulation

Services and v3 actions change in-memory state and push `state_changed` and `flightday/subscribe` updates, exactly as HA would.

| Call | Demo behaviour |
|---|---|
| `light.turn_on` / `turn_off` / `toggle` | State and brightness over `light_transition_s`. **Always the warmest colour temperature** (the warm rule applies in the demo too) |
| `switch.*`, `scene.turn_on` | On/off, or apply the scene's states |
| `media_player.*` | Play/pause/volume/mute/off. The position advances while playing |
| `climate.set_temperature` / `set_hvac_mode` | New setpoint or mode. The current temperature drifts toward the setpoint at 0.1° per minute in heat or cool |
| `vacuum.start` | Cleaning Kitchen → Living room → Hallway, 2 min per room. Battery drops 1 % per minute. Returning (1 min), then Docked. `pause` and `return_to_base` work |
| `flightday/action goodnight` | HA-API-V3 §9.6 on demo entities: lights off per `goodnight_off`, `sleep_mode` on, speaker at the sleep volume playing the sound, the `goodnight` event. Starts after `goodnight_delay_s` (3 s) so the hand-off is visible |
| "Preview the launch alarm" (Done screen, Settings) | A **60-second** full sequence on this screen: countdown, wake light ramp, liftoff, briefing |
| `snooze`, `up`, `scrub`, `advance`, `back_to_bed`, `wake_now` | §9 rules. In the demo, snooze lasts **1 minute** and the snooze card says "Demo: 1-minute snooze" |
| Check action ("Turn off") | Calls the action's service through the normal path. The check clears once its condition is gone |
| `flightday.post_line` / `report_check` and the rest (INTEGRATIONS §4) | The demo is the app's fake HA and **can't run user YAML or Python**. Extension calls come only from `extensions.json` (replay) and from a developer pane (Settings → Demo house → Extensions → "Post a sample line"). Real YAML and Python examples are validated on staging HA (FE-O8) |

**Derived values (`@derived`):**
- `next_liftoff` from the schedule entities;
- the launch object for the active scenario;
- sun times from latitude and longitude.

**State lifetime:**
- State lasts for the **session** only. Leaving the demo, or reloading, resets to the fixture.
- Leaving restores the real connection, or onboarding step 1.

## 6. Labels and exits

The demo is opt-in and always labelled. That's the no-fake-data rule at work.

| Surface | Label |
|---|---|
| Every area, top bar | Chip **Demo house · sample data**. Tap it: "Leave demo · Connect Home Assistant" |
| Night area and night overlay | **Demo house**, dim red, labels only (BRAND §2: night is quiet) |
| Widgets, Top Shelf, Watch complications, Live Activities | "Demo" in the title row |
| Weather credit | "Sample data". **The Apple Weather mark never appears in the demo**; nowcast `source` is `demo` |
| Site captures and press | "Sample data" |
| The Bin day line | Shown with its source, "Bin day", like any third-party line |

**Exits:** Settings → **Leave demo**, or the chip. Leaving clears all demo state.

## 7. Space: live or snapshot

- **`live` (default):** the client's normal public space feeds, labelled Real with "as of" times. A demo session makes **at
  most one Launch Library request per 15 minutes per device**, so it stays inside the free tier.
- **`snapshot`:** for screenshots, store art, the film and golden tests. Set it with `space=snapshot` (web) or
  `-FDSpace snapshot` (Apple). It uses `space/space-snapshot.json`, labelled "as of <captured_at>". `space/README.md` has the
  capture procedure; FE-W5 builds that tool. Captured data is never edited and launches are never invented.

## 8. Deterministic captures

| Platform | Recipe |
|---|---|
| Web / Android (Playwright on Omarchy, in Docker) | `index.html?mode=panel&demo=1&scenario=alarm&now=2026-11-16T06:41&space=snapshot&theme=tokyo-night` |
| Android device hook | `am start … --es q 'demo=1&scenario=alarm&now=2026-11-16T06:41&space=snapshot'` (the existing hook mechanism) |
| Apple (CaptureTests on the MacBook, one heavy job at a time) | Launch arguments `-FDDemo YES -FDScenario alarm -FDNow 2026-11-16T06:41 -FDSpace snapshot` |

- **Pick a Monday or Tuesday date** (for example 2026-11-16) for weekday-alarm scenes, and a **Wednesday** for the
  quiet-launch scene.
- **Before publishing, re-run the wallpaper audit** (flightday-site README). Demo mode hides no backgrounds by itself.
  Captures for the site use NASA backgrounds, or hide photo layers as `capture-sample.cjs` does.

## 9. App Review notes (paste into FE-A8)

> Flight Day works with Home Assistant, which reviewers won't have. Tap **Try the demo house** on the first screen. It runs a
> complete fictional home on the device with no account or network setup: the launch alarm (Settings → Preview the launch
> alarm, 60 seconds), Goodnight, lights, the thermostat, the robot vacuum and cameras (illustrations). Space data is live
> public data. A 60-second video of the app in a real home is linked below. The app collects no data (see the privacy
> policy).

## 10. Changing the fixture

- Edit the JSON, or `fixtures/_tools/gen_demo_house.py` and regenerate.
- Then run `check-demo-house.mjs` and privacy-guard.
- Any change that adds a field needs the contract first (ROLES, HA-API-V3 or INTEGRATIONS). The demo never gets fields the
  real integration doesn't have.
