# Flight Day integrations (FE-D8)

*Design lead, 14 November 2026. Binding for FE-H17, FE-W13, FE-A11, FE-S10 and FE-O8.*

> "We're building **integrations** that other people can decide to use or not, or build their own. That's why it's open
> source." — the maintainer

## 1. What an integration is

Everything Flight Day does beyond the clock is an **integration**: the launch alarm, Goodnight, Smart Comfort, the weather
sources, the robot vacuum, room readings, the AI planner and Systems check, Continue training, and any integration someone
else builds.

Every integration:
- **is optional.** Each one can be turned on or off in **Settings → Integrations**, and the rest of Flight Day keeps working.
- **shows its status.** On, Off, Needs setup, Unavailable, or Error, with a one-line summary.
- **is built on documented contracts:**
  - the roles it uses ([ROLES.md](ROLES.md))
  - the HA API it calls ([HA-API-V3.md](HA-API-V3.md))
  - for third-party integrations, the extension API in §4
- **is house-wide.** An admin turns it on or off for the whole house. Everyone can see the status.

**Naming.**
- In people-facing copy these are "integrations".
- On the wire, the enable switches stay `config.modules` (ROLES §3.4) and the statuses are `model.integrations`.
- The HA integration itself is "Flight Day for Home Assistant". "Integrations" inside Flight Day means its own list, and copy
  never shortens either one to "the integration".

## 2. Built-in integrations

**Core first** (ROLES §5). The alarm clock, countdown, briefing, clock and dashboard, calendar and weather work with **zero
roles**, and even without Home Assistant (standalone). Audio plays on the devices, dawn is visual on the screens, and
Goodnight dims the screens.

The rows below marked **core** are always available and need no devices. Every other row is an **optional integration that
lights up when its role is filled**. Settings → Integrations offers each one as "Add your speaker", "Add lights" and so on,
and never shows a missing device as a problem.

| Id (`modules` key) | Name | What it does | Uses (roles) | New-house default |
|---|---|---|---|---|
| `launch_alarm` | Launch alarm (**core**) | Countdown, liftoff, Snooze / I'm up / Scrub, briefing. Audio on the screens and visual dawn by default; the speaker volume ramp and the light ramp when those roles are filled | `sleep_speaker`, `alarm_speaker`, `wake_lights`, `ring_lights`, `wake_rule_*`, `due` (all optional) | On |
| `goodnight` | Goodnight (**core**) | Night screens and the sleep sound on the device by default; speaker sound and lights off when those roles are filled | `sleep_speaker`, `sleep_sound_on`, `goodnight_off` | On |
| `comfort_schedule` | Comfort schedule | Night, Wake and Day temperatures. Mode-preserving; Off is sacred | `thermostat` | Off until the person turns it on |
| `smart_comfort` | Smart Comfort (Labs) | Automatic heat and cool, fresh air, holds. Starts in shadow mode | `thermostat`, `weather`, `indoor_temperature` | Off |
| `weather` | Weather (**core**: Open-Meteo, free, no key) | The forecast, rain soon, alerts. **Sources**: any HA weather entity (for example AccuWeather or Apple WeatherKit through HA), the hub's next-hour rain (your own WeatherKit key), and built-in Open-Meteo. Each source can be turned off and reordered | `weather`, `weather_feels_like` | On |
| `room_sensors` | Room readings | Temperature and humidity per room (Telemetry). The HomePod bridge is a recipe | `indoor_temperature` | On if any sensor was found |
| `space` | Space (optional, on by default, no setup) | Launch manifest, globe, ISS passes, visible launches, Flight Director | — (public feeds; the hub is optional) | On |
| `cameras` | Cameras | Camera stills and tap-to-view, doorbell popup | `cameras`, `doorbell` | On if any camera was found |
| `vacuum` | Robot vacuum | Status, start/pause/dock, map. **Room cleaning through adapters** (Roborock first) | `vacuum`, `vacuum_map` | On if a vacuum was found |
| `countdowns` | Countdowns (**core**) | "<title> in N days" | — | On |
| `house_check` | **Systems check** (THEME-LEXICON) | What needs attention, from **checks** (§4.3). Severity is shown as **Caution** (`attention`) and **Warning** (`problem`). An optional AI summary needs `ai` | — (`ai` optional) | Off |
| `ai_brief` | AI brief | One AI-made line in the briefing, labelled AI-made | `ai` | Off |
| `flight_plan` | Flight Plan (AI planner) | An AI-made plan for the day from the calendar and routines | `ai` | Off |
| `builder_desk` | Builder desk | AI plan limits, agents and machines, from a hub with the usage collector | (hub) | Off |
| `morrowdock` | Continue training | A "Continue training" row with a Morrowdock deep link on Apple devices **where the app is installed** (CROSS-PRODUCT ladder step 1) | — | Off |

**Adapters** are code inside a built-in integration that speaks one vendor's extra features. Roborock room cleaning and
Bravia Picture off are adapters. An adapter is optional: without it, the integration uses generic HA services only. New
adapters come in as pull requests (§6).

## 3. Status and Settings → Integrations

### 3.1 Status (`model.integrations[]`, HA-API-V3 §6)

```json
{ "id": "comfort_schedule", "name": "Comfort schedule", "kind": "builtin", "provider": "flightday",
  "enabled": true, "status": "on", "summary": "Night 70° · Wake 72° · Day 73° from 9:00 AM",
  "reason": null, "uses": ["thermostat"], "docs": "https://flightday.app/integrations/comfort-schedule" }
```

| `status` | When | Example summary |
|---|---|---|
| `on` | Enabled, with every needed role present and healthy | "Weekdays 6:45 AM · Bedroom speaker · Bedroom lamp" |
| `off` | Disabled | "Labs · automatic heat and cool, shadow first" |
| `needs_setup` | Enabled or about to be enabled, but a needed role is missing (ROLES §5). `reason: {code: "missing_role", params: {role}}` | "Choose a thermostat" |
| `unavailable` | An entity it uses is unavailable. `reason: {code: "entity_unavailable", params: {entity_id}}` | "Bedroom speaker unavailable · volume control off" |
| `error` | The integration's own code failed. HA also gets a Repairs issue | "Stopped after an error · see Home Assistant" |

**Third-party integrations** (§4.4) report `kind: "external"` and `provider` (an HA domain, `automation`, or `script`). Their
status is `on`/`off`. When they haven't posted within their declared `stale_after`, the status is `unavailable`
("No update since 6:10 AM").

### 3.2 Settings → Integrations (every client, in its native style)

```
Integrations                                         Flight Day for Home Assistant 1.0.0
─────────────────────────────────────────────────────────────────────────────────────
Launch alarm         On             Weekdays 6:45 AM · Bedroom speaker · Bedroom lamp
Goodnight            On             Thunderstorm on the Bedroom speaker · lights off
Comfort schedule     On             Night 70° · Wake 72° · Day 73° from 9:00 AM
Smart Comfort  Labs  Off
Weather              On             Home forecast, then Open-Meteo
…
AI brief             Needs setup    Choose an AI model in Home Assistant
Bin day        By you  On           Posts a line the evening before collection
─────────────────────────────────────────────────────────────────────────────────────
Build your own · flightday.app/integrations
```

- **A row** shows the name, a status chip and the summary. Selecting it opens the detail view:
  - the **toggle** (admin only; for others it reads "Ask a Home Assistant admin to change this")
  - **Uses**: each role as a card that links to the Rooms & devices editor
  - for Weather, **source order and switches**
  - docs and provider
  - for external integrations, the last update and **Remove**
- **Status colours** follow PARITY R2.4: green on, muted off, caution needs setup or unavailable, red error.
- **At night** the screen stays dim red with labels only.
- **TV:** a D-pad list, then detail. **Watch:** a read-only list.
- **Writes** go through `flightday/config/update` (`modules.<id>`). The integration refuses to enable a module whose roles are
  missing (`module_requirements`). The UI says what's missing instead of failing.

## 4. Build your own: the public extension API

Four small surfaces are part of contract v3.0. The machine-readable service schemas are in
``contracts/integrations.v1.schema.json``; FE-H17 generates `services.yaml` from them. They need no Flight Day code changes and work from automations, scripts, or a
custom HA integration.

### 4.1 Role hints: HA labels

Any entity carrying the HA label **`flightday_<role>`** is a strong candidate for that role:
- examples: `flightday_wake_lights`, `flightday_sleep_speaker`, `flightday_due`, `flightday_cameras`;
- **+100** in the suggestion engine (ROLES §6.1), provided the domain fits;
- list roles always include labelled entities.

This lets people steer suggestions in the HA UI. It also lets integration authors document "label your device
`flightday_vacuum`". A role still needs a person to confirm it; nothing is applied silently.

**A label can't make an ineligible entity eligible.** Hidden, disabled, diagnostic and Flight Day's own entities never
qualify. Neither does an entity without the role's required capability, such as a "speaker" that can't set volume.
For entities that qualify, the label overrides the name, room and association heuristics: a labelled porch light can be a
wake light. The rules are in ROLES §6.1 (reason code `label_hint`).

### 4.2 Lines: briefing, Home and Night text

```yaml
action: flightday.post_line
data:
  source: x_bin_day          # a registered integration (§4.4)
  key: recycling             # one line per source+key; posting again replaces it
  text: "Recycling goes out tonight"   # ≤ 80 characters, plain text
  show: [briefing, home]     # any of briefing | home | night
  priority: normal           # normal | high (high sorts first; never changes sound or light)
  until: "{{ (today_at('09:00') + timedelta(days=1)).isoformat() }}"   # required, ≤ 48 h ahead
  icon: recycle              # optional, a name from contracts/icons.v1.json (an mdi: prefix is accepted and stripped)
  person: null               # optional people id: private to that person (shown only when they're in the crew)
```

- `flightday.clear_line {source, key}` removes a line. Lines also disappear at `until`.
- **Limits:** 20 lines per source; at most 3 shown per surface, with the rest behind "More".
- **Night lines** appear only in Night → Tonight. They never wake a screen and never make a sound.
- **Text:** stripped of control characters and trimmed to 80. Flight Day doesn't rewrite it, so follow §5.
- **Icons** (lines and checks): a fixed vocabulary of 48 semantic names in
  ``contracts/icons.v1.json``: recycle, trash, calendar, door, leak, thermometer, package, pet,
  plant, warning and so on. Each client draws them in its own set (the web line set, or SF Symbols on Apple). The rules:
  - **Malformed** (not matching `^(mdi:)?[a-z0-9-]{1,32}$`): `invalid`.
  - **`mdi:` prefix:** stripped, so `mdi:recycle` works.
  - **Unknown but well-formed:** the post still succeeds, the icon is dropped, and the service response carries
    `warnings: ["icon_unknown"]`. This keeps older integrations working when a newer client adds icons.
  - **Growth:** the list is additive within v1.

### 4.3 Checks: Systems check

```yaml
action: flightday.report_check
data:
  source: x_filter_reminder
  key: hvac_filter
  status: attention          # ok (clears it) | attention | problem
  title: "HVAC filter"       # ≤ 60
  detail: "Replace in 3 days"   # ≤ 120, optional
  since: "{{ now().isoformat() }}"
  morning: false             # true: a problem that changes the morning (GO-NO-GO §3). problem status only
  action:                    # optional one-tap fix, limited to the HA-API-V3 §1.4 allow-list
    label: "Turn off"
    domain: switch
    service: turn_off
    target: { entity_id: switch.porch_string_lights }
  person: null               # optional people id: private to that person, like lines
```

- `flightday.clear_check {source, key}` removes a check, and so does `status: ok`.
- **Where checks show:**
  - Systems check lists them: Warning first, then Caution.
  - The briefing shows a count line, for example "2 things need you".
  - With `ai` set and the AI summary on, one AI-made sentence summarises them, labelled AI-made.
- **Actions:**
  - Paired screens run them through `flightday/control`, under the screen's policy.
  - People run them as normal service calls.
  - Locks, alarm panels and thermostats can't be check actions.

### 4.4 Registering an integration

```yaml
action: flightday.register_integration
data:
  id: bin_day                # becomes x_bin_day
  name: "Bin day"
  description: "Posts a line the evening before collection"   # ≤ 120
  provides: [lines]          # any of lines | checks | role_hints
  docs_url: "https://example.org/bin-day"   # optional
  version: "1.0.0"           # optional
  stale_after: "36:00:00"    # optional: unavailable if nothing was posted for this long
```

- **Idempotent.** Call it when Flight Day is ready, following the §4.7 pattern: the `ready` event plus HA start for
  automations, or a check that the entry is `LOADED` for custom integrations. A custom integration can call it from `async_setup_entry` once Flight Day is loaded. Calling it again
  updates the name, description and version.
- **New integrations start enabled** (`modules.x_<id>: true`), because an admin's automation or integration registered them.
  The person can turn one off in Settings, which hides its lines and checks without deleting them.
- **Removing:** `flightday.unregister_integration {id}`, or **Remove** in Settings, removes it and its lines and checks.
- **Unknown sources:** posting from an unregistered `source` returns `unknown_source`.
- **Who may call these services:** admin, user and system, as for every `flightday.*` service. Paired screens can't
  (HA-API-V3 §1.3).

### 4.5 Reacting to Flight Day: the `flightday` event and the entities

Automations can use the `flightday` bus event (HA-API-V3 §4.1) and the integration's entities. This is the most common way
to "integrate" without any Flight Day change.

**Pick the right moment:**
- `wake` is **liftoff**, T−0. The person may still be asleep and may snooze, so only quiet, reversible things should react
  to it.
- `up` means the morning is over: someone pressed **I'm up**. It also fires with `by: timeout` after 15 unanswered minutes,
  which is not a confirmed wake, so filter that out.
- Anything that uses energy or makes noise, like coffee, reacts to a confirmed `up`:

```yaml
alias: "Coffee when you're up"
triggers:
  - trigger: event
    event_type: flightday
    event_data: { action: up }
conditions:
  - condition: template
    value_template: "{{ not trigger.event.data.test and trigger.event.data.by != 'timeout' }}"
  - condition: time
    after: "05:00:00"
    before: "12:00:00"
actions:
  - action: switch.turn_on
    target: { entity_id: switch.coffee_maker }
```

### 4.7 Startup, persistence and provider

**Startup:**
- The `flightday.*` services are registered in `async_setup`, before the config entry and its entities load.
- A call made before the entry is loaded fails with `not_ready`. It's retryable: wait for `ready`.
- When the entry has loaded, the integration fires **`flightday {v: 3, action: ready, version}`** once. Examples register on
  this event.
- **Don't miss `ready`.** It fires once per load.
  - **Custom integrations** that may set up after Flight Day (for example because their manifest depends on `flightday`)
    must check at their own setup whether the `flightday` config entry is already `LOADED`. If it is, act straight away.
    They should still listen for later `ready` events, which come with reloads.
  - **YAML automations** use two triggers: the `flightday` event with `action: ready`, and HA's own
    `trigger: homeassistant` with `event: start`. Registration is idempotent, so firing twice is harmless.
  - `not_ready` stays retryable.

**Persistence:**
- The integration registry, lines and checks are stored in `.storage/flightday` and survive restarts.
- Lines keep their `until`; expired lines are dropped on load. Checks persist until cleared or until their source is
  unregistered.
- `stale_after` is measured from the last post. An integration with nothing posted since the restart is judged by its
  stored `last_post_at`.

**Provider:** this is never a caller-supplied field. The integration derives it:
- Called **from a service call**, it's decided from the call's context:
  - `user` when `context.user_id` belongs to a person;
  - `automation` or `script` when HA attributes the call to one (best effort, from the context's parent);
  - otherwise `system`.
- Called **in-process, from Python**, through the helper `flightday.api.async_register_integration(hass, domain=…, …)`:
  `integration:<domain>`. Custom integrations run inside HA and are trusted code, so the domain they pass is accepted.
- Settings shows the provider as "By you" for `user`, `automation` and `script`, or as the integration's name.

### 4.6 Reading

Any client, dashboard card or tool can read `flightday/model` (`integrations`, `lines`, `checks`, `launch`) and subscribe with
`flightday/subscribe`. **Nothing else is public API:** client internals, the hub's private endpoints and storage formats may
change without notice.

## 5. Rules for integration authors

These are review rules for the catalog (§6) and good manners for everyone else.

1. **Honest data.** Post a line only when you know it's true. Say "as of" when data is old, and clear lines that stopped
   being true. Never post sample data outside the demo house.
2. **Voice (BRAND §2):**
   - plain, short, numbers over adjectives
   - at most one mission word
   - sentence case
   - no exclamation marks and no emoji in text; use `icon`
   - "Recycling goes out tonight", not "🚀 Don't forget the bins!!"
3. **Quiet nights.** Night lines are text only. Integrations never play sound, turn on lights or wake bedroom screens at
   night. The alarm is the one exception, and it's built in.
4. **Warm light.** If your automation reacts to Flight Day events and sets lights, use the warmest colour temperature.
   Built-in Flight Day writes enforce it; your automation should too.
5. **Thermostat Off is sacred.** Never turn a thermostat on from Off in reaction to Flight Day.
6. **Privacy.** Lines and checks appear on every screen in the house, shared rooms included. Use `person` for anything
   personal. Never post credentials, addresses or health data.
7. **Rate.** Update a line when it changes, not on a timer. A few posts per hour per source is plenty.

## 6. Examples and the catalog

`examples/integrations/` in the `flightday` repo (FE-O8). Each example runs against the demo house and the staging HA:

| Example | Shows | Files |
|---|---|---|
| `bin-day/` | Register, then a line the evening before collection, cleared the next morning | `bin_day.yaml` (2 automations) |
| `filter-reminder/` | A check that turns from attention to ok, with no action | `filter_reminder.yaml` |
| `porch-lights-check/` | A check with a one-tap **Turn off** action | `porch_lights.yaml` |
| `coffee-when-up/` | Reacting to a confirmed `up` (§4.5), excluding tests and timeouts | `coffee.yaml` |
| `label-a-wake-light/` | A role hint through an HA label (§4.1), with screenshots of the HA label UI | `README.md` |
| `custom-integration-minimal/` | A 40-line custom HA integration (`flightday_example`) that registers itself and posts one line from a sensor it creates. The template for "my integration provides Flight Day lines" | `custom_components/flightday_example/{__init__.py, manifest.json}` |

**The catalog** at flightday.app/integrations (FE-S10) lists the built-ins plus community integrations that:
- follow §5;
- have a public repo and docs;
- are submitted by pull request to `flightday-site` with a one-line description and a Real or Sample screenshot.

Being listed never means Flight Day runs that code. People install it themselves.

**New built-ins, adapters and roles** come in as pull requests to `flightday` and `flightday-ha`, following CONTRIBUTING.

## 7. Versioning

The extension API is part of contract **3.0**. Changes are additive within 3.x (HA-API-V3 §0): new optional fields, new
`show` places, new `provides` kinds. A breaking change needs contract 4, with one release of overlap.

People-facing check severities are **Caution** (`attention`) and **Warning** (`problem`). The wire values do not change.
