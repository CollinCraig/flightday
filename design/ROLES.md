# Roles v1: the house config contract (FE-D1)

*Design lead, 14 November 2026. This contract is binding for FE-H3, FE-H4, FE-W1 and FE-A1.*

- **Schema:** ``contracts/roles.v1.schema.json`` (JSON Schema 2020-12).
- **Conformance fixtures:** [`../fixtures/synthetic-homes/`](../fixtures/synthetic-homes/) (FE-D5).
- **API:** [Home Assistant API](HA-API-V3.md).
- **Compatibility:** §9 lists changes to earlier role definitions.

## 1. What it is

The **house config** is a single document. It lists who lives in the house, the rooms, which device does each job (roles), the
screens, which modules are on, and the countdowns. Rules:

- **Storage:** the Flight Day integration stores it in `.storage/flightday`.
- **Serving:** clients receive it inside `flightday/model`, together with derived fields such as names and the home location.
  Screens receive a redacted copy (HA-API-V3 §6).
- **Writing:** admins write it through `flightday/config/update`, with optimistic concurrency on `revision`.
- **No device ids in clients.** Clients never keep their own device ids. Every device-specific behaviour reads a role.

**API form (what this schema validates):**
- Every key is present.
- An unset single role is `null`, and an unset list role is `[]`.

**Stored form (§7):** each role is wrapped as `{value, source, updated_at}`.

## 2. Document shape

The demo house, abridged. The full file is `fixtures/demo-house/model.json` (FE-D3).

```json
{
  "version": 1,
  "home": { "name": "Demo house", "zone": "zone.home" },
  "people": [
    { "id": "sam", "person": "person.sam", "notify": "notify.mobile_app_sams_phone", "wakes": true,
      "legacy_key": null, "private_sources": [], "builder_desk": false },
    { "id": "riley", "person": "person.riley", "notify": null, "wakes": true,
      "legacy_key": null, "private_sources": [], "builder_desk": false }
  ],
  "rooms": [
    { "area": "bedroom", "kind": "bedroom" },
    { "area": "living_room", "kind": "living" },
    { "area": "porch", "kind": "outdoor" }
  ],
  "roles": {
    "bedroom": "bedroom",
    "sleep_speaker": "media_player.bedroom_speaker",
    "alarm_speaker": null,
    "sleep_sound_on": "speaker",
    "wake_lights": ["light.bedroom_lamp"],
    "ring_lights": [],
    "goodnight_off": { "lights": "all", "switches": ["switch.porch_string_lights"], "media": "all", "except": [] },
    "thermostat": "climate.hallway",
    "thermostat_sensor": null,
    "indoor_temperature": [{ "temperature": "sensor.bedroom_temperature", "humidity": "sensor.bedroom_humidity", "area": "bedroom", "weight": 1 }],
    "weather": ["weather.home", "open_meteo"],
    "weather_feels_like": null,
    "agenda_calendars": ["calendar.family", "calendar.sam"],
    "wake_rule_calendars": ["calendar.family", "calendar.sam"],
    "wake_rule_due": false,
    "due": ["todo.chores"],
    "vacuum": "vacuum.robot",
    "vacuum_map": "image.robot_map",
    "cameras": [{ "entity": "camera.front_door", "slot": "front", "last_event": null, "battery": false }],
    "doorbell": "event.front_door_ding",
    "security": null,
    "tvs": [{ "media_player": "media_player.living_room_tv", "remote": "remote.living_room_tv",
              "streamer": null, "area": "living_room", "extras": ["bring_to_front"] }],
    "ai": null,
    "hidden": []
  },
  "screens": [],
  "modules": { "launch_alarm": true, "goodnight": true, "comfort_schedule": false, "smart_comfort": false,
               "space": true, "cameras": true, "vacuum": true, "countdowns": true, "builder_desk": false,
               "ai_brief": false, "flight_plan": false },
  "countdowns": [{ "id": "cd_trip01", "title": "Trip to Yellowstone", "date": "2026-12-20", "show": ["briefing", "night"] }]
}
```

## 3. Field reference

### 3.1 `home`, `people`, `rooms`

**Display term: Crew** (the maintainer, 14 Nov). `people[]` is shown as **Crew** and each entry as a **crew member**. The
wire key stays `people`, because `crew` already means *who wakes on a given launch* (`crew_<day>`, the event's `crew`).

**Shared by default.** The house's alarm schedule, TVs, rooms, comfort and Goodnight belong to the whole crew. Per-person data
exists only where it's naturally personal:
- the phone that wakes them (`wakes_person`);
- presence;
- `private_sources`, which is opt-in and empty by default;
- future per-person preferences.

Adding a crew member never splits shared behaviour.

| Field | Meaning | Default from suggestions |
|---|---|---|
| `home.name` | Shown in onboarding and Settings | HA `location_name` |
| `home.zone` | Location for weather, sun times, ISS passes and visible launches | `zone.home` |
| `people[].id` | Stable wire key used in crew selects and in event `crew` lists. Never shown; the display name comes from the person's `friendly_name` in the model | slug of the first word of the friendly name, with `_2`, `_3` added for duplicates |
| `people[].notify` | The person's phone, for quiet-launch alarms and Smart Comfort notices | `notify.mobile_app_<device>` for the person's mobile_app device tracker, if the service exists |
| `people[].wakes` | Included in "Everyone" launches | `true` when the person has an HA user |
| `people[].private_sources` | Calendars and lists that belong to this person. They are left out of an alarm briefing whose crew doesn't include them | `[]` |
| `people[].builder_desk` | The Builder desk and AI lines belong to this person. On a quiet launch they show only if this person is in the crew | `false` |
| `people[].legacy_key` | The wake v2 crew key. Legacy house import only; requires the integration's `legacy_v2` option | `null` |
| `rooms[]` | HA areas, each with a Flight Day kind (§6.1). Every area in the house is listed | all areas |

### 3.2 Roles

| Role | Type | Used by | `null` / `[]` means |
|---|---|---|---|
| `bedroom` | area | Launch alarm (quiet-launch exclusions), wake-light suggestions, night rules | Quiet launches skip no lights. No bedroom-specific night rules |
| `sleep_speaker` | media_player (volume_set) | Goodnight volume, sleep sound, alarm volume ramp, night volume readout | **Optional.** Without it, alarm and sleep audio play **on the screens themselves** (`sleep_sound_on: screens`) at each device's own volume. No speaker volume is shown |
| `alarm_speaker` | media_player | Alarm volume ramp, if it should differ from the sleep speaker | Use `sleep_speaker`; with neither, screen audio |
| `sleep_sound_on` | `screens` · `speaker` · `screen:<id>` · `off` | Who produces the audio.<br>• **`screens`** (the default without a speaker): every alarm screen plays the alarm audio itself. The sleep sound plays on the alarm screens in the bedroom area, or, if there are none, on the screen that started Goodnight.<br>• `speaker`: the integration plays on `sleep_speaker` / `alarm_speaker`.<br>• `screen:<id>`: that screen only. Its audio may route to `sleep_speaker`, for example a TV with a soundbar.<br>• `off`: no sound | — |
| `wake_lights` | light or switch[] | Ramp from current brightness to 100 % across the countdown, curve x^1.6, steps of at least 15 s, **always the entity's warmest colour temperature**. Switches only switch on at the end | **Optional.** Without lights, dawn is **visual on the screens**: the dawn scene plus screen brightness rising where the device allows (panel backlight, iPhone or iPad screen brightness while in front). Nothing in the house is touched |
| `ring_lights` | light or switch[] | On at liftoff and at I'm up; off at Snooze and Scrub. **Full launches only** | — |
| `goodnight_off` | object | What Goodnight turns off. `all` means every light or media player in the house except the sleep speaker, the TVs of screens in the bedroom, the `except` list and `hidden` | Nothing is turned off. **Goodnight still works:** screens go to night (dark or dim per screen) and the sleep sound starts on the device (`screens`) |
| `thermostat` | climate (target temperature) | Thermostat card, comfort schedule, Smart Comfort | Comfort modules are off |
| `thermostat_sensor` | sensor | Current temperature when the climate entity reports none (the Lyric case) | Use the climate entity's `current_temperature` |
| `indoor_temperature` | room sensor[] | Room readings (Telemetry), the Smart Comfort blend. `weight` runs 0–2; 0 means shown but not blended | No room readings |
| `weather` | `weather.*` or `open_meteo`, ordered | Section-by-section fallback. `open_meteo` is built in and **always last**; the integration appends it if missing | — (it always contains `open_meteo`) |
| `weather_feels_like` | sensor | "RealFeel" / "Feels like" when the weather entity has no apparent temperature | Use the weather entity's apparent temperature or Open-Meteo's |
| `agenda_calendars` | calendar[] | Today, Tomorrow, the briefing | No agenda |
| `wake_rule_calendars` | calendar[] | First timed event in [launch_at, launch_at + 6 h], minus the ready lead, can set the deadline | Calendars never move the deadline |
| `wake_rule_due` | bool | Items in `due` that are due before 12:00 can set the deadline | — |
| `due` | calendar or todo[] | "Due next". A leading `[TAG]` in a title becomes a chip | No Due tile |
| `vacuum`, `vacuum_map` | vacuum, image | Vacuum card, map | Vacuum module is off |
| `cameras` | slot[] | Camera tiles, still fallback. Battery cameras go live only on a tap, for 60 s | Cameras module is off |
| `doorbell` | event, binary_sensor or camera | Doorbell popup (tap to view) | No popup |
| `security` | alarm_control_panel | Status line and briefing | — |
| `tvs` | tv[] | Handoff (streamer), "Back to Apple TV", bring-to-front (`androidtv_remote` activity), Bravia Picture off (the `bravia_picture_off` extra also needs a PSK stored by Flight Day, or the optional `picture_commands` house adapter; HA-API-V3 §9.10) | — |
| `ai` | ai_task | AI brief line, Flight Plan, AI comfort plan | AI modules are off |
| `hidden` | entity[] | Never listed in the Lights, Speakers or Scenes lists | — |

### 3.3 `screens`

Each screen is created by pairing or by `flightday/screen/register` (HA-API-V3 §5). Admins can edit it.

| Field | Meaning | Default |
|---|---|---|
| `id` | `scr_` followed by 4–12 characters. Assigned by the integration and never reused | — |
| `name` | For example "Bedroom TV" | the name chosen at approval |
| `kind` / `platform` | Device class and OS | reported by the client |
| `area` | The room the screen is in | chosen at approval or in onboarding |
| `tv` | The TV this screen runs on: a `tvs[].media_player`. It defines the screen's "own TV" for room scope (HA-API-V3 §1.4) and for bring-to-front. Must match a `tvs[]` entry (V11) | At approval: the single `tvs[]` entry in the screen's area when the screen is a TV; else asked; `null` for other kinds |
| `night` | `dark` (true black or backlight off), `dim` or `stay_on` | `dark` in the bedroom, `dim` elsewhere |
| `alarm` | The screen joins launches | `true` for screens in the bedroom area and for panels; `false` for other TVs |
| `control` | What a **paired** screen may control through `flightday/control` (HA-API-V3 §1.4): `none`, `room` (its own area plus the roles its features use) or `house`. Paired screens use a read-only HA user, so this is their only path to devices. Clients signed in as a person use that person's own HA permissions, and this field doesn't apply to them | `house` for panels, tablets, browsers and TVs; `none` for watches |
| `wakes_person` | Phone or Watch: this device wakes that person on quiet launches (replaces `launch_phone_<person>`) | `null` until the person turns it on |
| `legacy_id` | wake v2 device id. Legacy house import only | `null` |

### 3.4 `modules`, `countdowns`

- **Modules** are on/off switches. **People see them as Integrations** (Settings → Integrations, [INTEGRATIONS.md](INTEGRATIONS.md)).
  The wire key stays `modules`. Built-in integrations are fixed keys. Third-party integrations add `x_<id>` keys when they
  register (INTEGRATIONS §4.4). §5 lists which roles each one needs.
- **Countdowns** show as "<title> in N days". They appear while today is earlier than `date` and disappear from local
  midnight on `date`. One day left reads "in 1 day". This is the existing Part 107 behaviour, generalised.

## 4. Validation (the integration's write path)

Schema validation comes first. Then the integration checks the rules below and answers with HA-API-V3 error codes.

| # | Rule | Error |
|---|---|---|
| V1 | The schema validates | `invalid` (with a JSON pointer) |
| V2 | Every entity id exists in HA's states or entity registry | `unknown_entity` |
| V3 | Every area exists | `unknown_area` |
| V4 | Each entity fits its role:<br>• `sleep_speaker` and `alarm_speaker` support volume_set<br>• `thermostat` supports a target temperature<br>• `ai` is an `ai_task` entity that supports `generate_data` | `unsupported_entity` |
| V5 | `sleep_sound_on: screen:<id>` names a screen in `screens` | `unknown_screen` |
| V6 | `weather` ends with `open_meteo` | none: the list is normalised (moved or appended) |
| V7 | These are unique: people ids, `person` entities, screen ids, countdown ids | `duplicate` |
| V8 | `wakes_person` names a people id | `unknown_person` |
| V9 | `legacy_key` and `legacy_id` are set only when the integration option `legacy_v2` is on | `legacy_disabled` |
| V10 | `private_sources` should appear in `agenda_calendars`, `due` or `wake_rule_calendars` | warning in the response, not an error |
| V11 | `screens[].tv`, when set, equals some `tvs[].media_player` | `unknown_entity` |
| V12 | `sleep_sound_on: speaker` needs a `sleep_speaker` (or `alarm_speaker`) | none: normalised to `screens`. Removing the speaker never silences the alarm |

**At run time.** An entity that disappears later never causes a guess:
1. The feature that needs it degrades.
2. The client shows what's missing ("Bedroom speaker unavailable · volume control off").
3. HA gets a Repairs issue `role_entity_missing` with `{role, entity_id}`.
4. When a person who appears in a crew select is removed, that select falls back to `everyone`, and a Repairs note
   says so.

## 5. Core and optional integrations

**The core needs zero roles** (the maintainer's product principle, 14 Nov: "it can start as an alarm clock with a bunch of
other integrations"). With only a screen, and HA optional, Flight Day is a complete alarm-clock dashboard:

| Core | How it works with no roles |
|---|---|
| Alarm clock and countdown | Screens run the countdown, play the alarm audio themselves, and show the visual dawn. Phones use their system alarm (AlarmKit or a time-sensitive notification) |
| Morning briefing | Weather, Today, what's due, lines, and the next launch when Space is on. Each section hides when it has no source |
| Clock and dashboard | Always |
| Calendar (Today and agenda) | `agenda_calendars` when HA is connected. Standalone uses the device calendar |
| Weather | **Open-Meteo, free, no key, always present** (`weather` always ends with `open_meteo`) |
| Goodnight | Screens dim to night; the sleep sound plays on the device |
| Space | **Optional.** On by default, no setup, public data |

Everything else is an **optional integration that lights up when its role is filled**: speakers and Sonos volume, wake and
ring lights, thermostat and Smart Comfort, vacuum, room readings, cameras, TVs, Continue training, AI. A missing role never
blocks the core, never shows as an error, and is offered in Settings → Integrations as "Add …".

## 5.1 Modules and the roles they need

| Module | Needs | Without it |
|---|---|---|
| `launch_alarm` | Nothing. Screens and phones run the alarm; `sleep_speaker` adds the volume ramp and `wake_lights` the light ramp | — |
| `goodnight` | Nothing | — |
| `comfort_schedule` | `thermostat` | Off: "No thermostat chosen · comfort is off" |
| `smart_comfort` (Labs) | `thermostat`, `weather`, and either `indoor_temperature` or the thermostat's current temperature | Off, with the missing role named |
| `cameras` | at least one entry in `cameras` | Off |
| `vacuum` | `vacuum` | Off |
| `ai_brief`, `flight_plan` | `ai` | Off: "Choose an AI model in Home Assistant to turn this on" |
| `builder_desk` | a hub with usage data (HA-API-V3 model `hub`) | Off |
| `space`, `countdowns` | Nothing | — |
| `weather` | Nothing (`open_meteo` is always there) | — |
| `room_sensors` | at least one entry in `indoor_temperature` | Off |
| `house_check` | Nothing. The AI summary needs `ai` | — |
| `morrowdock` | Nothing in HA. Shown only on Apple clients where the app is installed | Hidden elsewhere |
| `x_<id>` (third party) | Registration (INTEGRATIONS §4.4) | — |

The integration refuses to turn on a module whose needs aren't met (`module_requirements`).

## 6. Suggestion engine (`flightday/roles/suggest`)

The engine is implemented once, in Python, in the integration (FE-H4). The web client's Tier 1 suggestions (FE-W1) and
any Swift Tier 1 code (FE-A1) must produce **the same picks on `fixtures/synthetic-homes/`**. The rules below are the
spec, and the fixtures are the conformance test.

### 6.1 Common rules

- **Eligible entities.** The entity is in `get_states`. In the registry, `disabled_by`, `hidden_by` and
  `entity_category` are all null. It isn't in `hidden`. **Its platform isn't `flightday`**: the integration's own
  entities are never suggested and never appear in `lists`.
- **Area of an entity:** the entity's `area_id`, else its device's `area_id`, else null.
- **Name:** `attributes.friendly_name`, lower-cased for matching.
- **Platform:** the registry `platform`.
- **Unavailable:** an entity whose state is `unavailable` scores −10.
- **Label hint** (INTEGRATIONS §4.1): an entity with the HA label `flightday_<role>` scores **+100** for that role. List
  roles always include labelled entities. Fixtures carry no labels, so this doesn't change D5 results.
  - **A label never overrides:**
    - the common eligibility rules above: hidden, disabled, category, platform `flightday`, `hidden`
    - the role's required domain or capability, for example volume_set and play_media for a speaker, or target
      temperature for a thermostat
  - An entity that fails either gets no bonus and is not included.
  - **A label does bypass**, for an entity that passes, the name, room-kind and association heuristics and their
    penalties. A labelled porch light can be a wake light, and a labelled TV soundbar a sleep speaker.
  - The reason code is `label_hint`. A labelled pick is still a suggestion; a person confirms it.
- **Room kind.** Apply these patterns to the area name, case-insensitive. The **first match** wins:

| Order | Kind | Pattern |
|---|---|---|
| 1 | bathroom | `bath\|toilet\|\bwc\b\|restroom\|shower` |
| 2 | guest | `guest\|spare` |
| 3 | kids | `kid\|child\|nursery\|baby` |
| 4 | bedroom | `bed\|master\|primary\|sleep` |
| 5 | kitchen | `kitchen` |
| 6 | dining | `dining` |
| 7 | living | `living\|lounge\|family room\|\bden\b\|sitting` |
| 8 | office | `office\|study\|desk\|workroom` |
| 9 | hallway | `hall\|entry\|foyer\|stair\|landing\|corridor` |
| 10 | garage | `garage` |
| 11 | outdoor | `porch\|patio\|yard\|garden\|deck\|balcony\|outdoor\|outside\|terrace\|driveway\|pool` |
| 12 | other | anything else |

### 6.2 Deciding single-pick roles

This applies to `bedroom`, `sleep_speaker`, `thermostat`, `vacuum`, `doorbell` and `security`. Sort candidates by
score; ties go to the lower `entity_id` or `area_id`.

| Top score | Gap to the second | Result |
|---|---|---|
| ≥ 60 | ≥ 20, or there's no second | `confidence: high`, `ask: false`, pick the top |
| ≥ 60 | < 20 | `confidence: low`, `ask: true`, pick (pre-select) the top |
| 30–59 | — | `confidence: low`, `ask: true`, pick the top |
| < 30, or no candidates | — | `pick: null`, `confidence: none`, `ask: false` (the feature stays off; plain copy explains) |

**Derived roles** are `alarm_speaker`, `sleep_sound_on`, `thermostat_sensor`, `vacuum_map` and
`weather_feels_like`. They are deterministic:
- When the rule finds an entity: `confidence: high`, `ask: false`.
- Otherwise: `null` with `confidence: none`.

**List roles** follow the per-role rule below.

### 6.3 Scores per role

| Role | Candidates | Points |
|---|---|---|
| `bedroom` | areas of kind `bedroom`. If the house has **exactly one living area** (an area whose kind isn't bathroom, hallway, garage or outdoor), that area too | kind bedroom +60 · name `primary\|master\|main` +10 · area holds a light or media_player +10 · the only living area +40 |
| `sleep_speaker` | `media_player` supporting VOLUME_SET (4) **and** PLAY_MEDIA (512) | base +20 · area is the picked bedroom +40 · speaker platform +20 (`sonos`, `linkplay`, `squeezebox`, `music_assistant`, `heos`, `bluesound`, `yamaha_musiccast`, `bose`; `cast` when the device model matches `nest audio\|nest mini\|home mini\|google home\|nest hub\|speaker`; `apple_tv` when the model matches `homepod`) · name matches `bed` +15 · `device_class: tv` −40 · TV or streamer platform −30 (`braviatv`, `webostv`, `samsungtv`, `androidtv`, `androidtv_remote`, `roku`, `vizio`, `philips_js`; `apple_tv` with model `apple tv`; `cast` with model `chromecast\|google tv`) · group −30 (platform `group` or `universal`, or name matches `group\|everywhere\|all speakers\|whole house`) · cloud account player −20 (`spotify`) · unavailable −10 |
| `alarm_speaker` | — | always `null` (same as the sleep speaker), `high` |
| `sleep_sound_on` | — | `speaker` if `sleep_speaker` was picked, else **`screens`** (audio on the devices, §5) |
| `wake_lights` | in the picked bedroom: `light.*` (+60), and `switch.*` whose name matches `\blamp\b\|\blights?\b` (+50) | pick every candidate scoring ≥ 40. Confidence is `high` if the bedroom is high and there's at least one pick; `low` if the bedroom is low; `none` if there are no candidates. `ask` follows `low` |
| `ring_lights` | — | always `[]`, `high`, `ask: false` (an advanced setting) |
| `goodnight_off` | — | `{lights: "all", switches: [every switch whose name matches `\b(lamp\|lights?\|string\|led)\b`], media: "all", except: []}`, `high` |
| `thermostat` | `climate` supporting TARGET_TEMPERATURE (1) or TARGET_TEMPERATURE_RANGE (2) | base +30 · `hvac_modes` contains heat +20 · contains cool +20 · area kind hallway or living +10 · name matches `portable\|space heater\|\btrv\b\|radiator\|valve\|window\|pool\|spa\|water heater` −40 · unavailable −10 |
| `thermostat_sensor` | `sensor` with `device_class: temperature` on the thermostat's device | pick it if found |
| `indoor_temperature` | `sensor` with `device_class: temperature` and an area that isn't outdoor; not on **any device that has a `climate` entity**; name doesn't match `cpu\|processor\|battery\|outdoor\|outside\|soil\|water\|pool\|fridge\|freezer\|oven\|probe\|dew` | one entry per sensor. `humidity` = the `device_class: humidity` sensor on the same device; else a humidity sensor in the same area whose `entity_id` is the temperature id with `temperature` replaced by `humidity`; else null. `weight: 1`. Confidence `low` with `ask: true` when there's anything; else `[]` with `none` |
| `weather` | `weather.*` | base +40 · hourly forecast (feature 2) +20 · daily forecast (feature 1) +10 · unavailable −30. Keep everything ≥ 40, best first. Ties go by platform order: `weatherkit`, `accuweather`, `pirateweather`, `openweathermap`, `tomorrowio`, `met`, `nws`, `metoffice`, then alphabetical, then `entity_id`. Append `open_meteo`. `high` |
| `weather_feels_like` | going down the picked weather list, the first whose device has a `sensor` named `realfeel\|feels like\|apparent` | pick it if found |
| `due` | `calendar.*` named `due\|assign\|homework\|course\|canvas\|instructure` (so `coursework` matches through `course`); `todo.*` supporting a due date (feature 16 or 32) | pick them all; `low`, `ask: true`; `none` when empty |
| `agenda_calendars` | `calendar.*` not picked for `due`; platform isn't `holiday`; name doesn't match `holiday\|birthday\|moon\|sports\|fixtures\|weather\|tv` | pick them all; `high`, `ask: false` |
| `wake_rule_calendars` | agenda calendars whose name contains a picked person's first name, or matches `family\|home\|shared\|household` | pick them all; `high` when there's at least one, else `[]` with `none`; `ask: false` |
| `wake_rule_due` | — | `true` when `due` contains at least one **calendar** (course-like); todo lists alone don't move a wake time |
| `vacuum` | `vacuum.*` | base +60 · unavailable −10 |
| `vacuum_map` | `image.*` on the vacuum's device named `map` | the lowest `entity_id` |
| `cameras` | `camera.*` | `slot` from the name: front `front\|door\|porch\|entry\|doorbell` · drive `drive\|garage\|car` · yard `back\|yard\|garden\|patio\|side` · indoor `living\|kitchen\|nursery\|baby\|indoor\|room\|hall\|office\|bedroom\|den` · otherwise other. `last_event` = an `image.*` on the same device named `event\|snapshot`. `battery` = the device has a `device_class: battery` sensor, or the platform is `eufy_security`, `ring`, `blink` or `aarlo`. Pick them all; `low`, `ask: true` |
| `doorbell` | `event.*` with `device_class: doorbell` (+70); `binary_sensor` named `ding\|doorbell` (+50); `camera` named `doorbell` (+40) | single-pick rule |
| `security` | `alarm_control_panel.*` | base +60 |
| `tvs` | `media_player` with `device_class: tv`, or a TV platform (`braviatv`, `webostv`, `samsungtv`, `androidtv_remote`, `androidtv`, `vizio`, `philips_js`) | **One TV per area.** Prefer an IP-control platform (`braviatv`, `webostv`, `samsungtv`, `vizio`, `philips_js`) over `androidtv_remote` / `androidtv` for `media_player`.<br>• `remote`: the `remote.*` on the same device, else the one in the same area.<br>• `streamer`: a media_player in the same area that is `apple_tv` with an Apple TV model, or `cast` / `androidtv` with a model matching `chromecast\|google tv\|shield\|fire tv`, and is not the TV itself.<br>• `extras`: `bravia_picture_off` when the TV is `braviatv`; `bring_to_front` when an `androidtv_remote` remote exists for it.<br>Confidence `high` when every TV has an area; else `low` |
| `ai` | `ai_task.*` | **Never pre-selected:** `pick: null`. `confidence: low`, `ask: true` when there are candidates (opt-in); `none` otherwise |
| `hidden` | — | `[]` |

**Clarifications (14 Nov, from the FE-H4 build):**
1. **Per-role rules win** over the general derived-role rule. `alarm_speaker` is always `null` with `high`;
   `sleep_sound_on` is `speaker` or `screens`, both with `high`.
2. **Penalties don't stack.** For `weather`, the −30 unavailable penalty replaces the common −10.
3. **Ties not covered elsewhere** break by ascending `entity_id`. That includes the order of candidates, which remote or
   streamer goes with a TV, and which `image` a camera or vacuum gets.
4. **Reasons** are encoded as `{code, params}`. `summary` is rendered from them.
5. **TVs without an area are not grouped.** Each one is its own entry with `area: null`, after the TVs that have an area,
   in `entity_id` order. `remote` and `streamer` come only from the same device; otherwise they're null.
6. **`indoor_temperature` candidates must have an area**, because the schema requires one.
7. **Name patterns are whole words** where §6.3 shows `\b`. Without that, "F**light** Day" matched `light` (found while
   building the demo house). The `flightday` platform is excluded everywhere.

**Ordering and derived values:**
- List picks are ordered by score (highest first), then by `entity_id`. `tvs` is ordered by `area_id`, and TVs without an
  area come last. `rooms` are ordered by `area_id`, and `people` by `person` entity id.
- `people[].notify`: follow the person's `device_trackers` attribute to the tracker's device (platform `mobile_app`).
  Compare the device name, lower-cased with everything except a–z and 0–9 removed, against each `notify.mobile_app_*`
  service suffix with its underscores removed. Use the first match in service-name order. This deliberately doesn't
  reimplement HA's slugify: "Jordan's Pixel" matches both `mobile_app_jordans_pixel` and `mobile_app_jordan_s_pixel`.
- `people[].id`: the first word of the friendly name, lower-cased, with anything other than a–z and 0–9 replaced by
  `_`. Duplicates get `_2`, `_3` and so on, in `entity_id` order.

**The rest of the suggestion:**
- `home`: `{name: location_name, zone: "zone.home"}`.
- `rooms`: every area, with the kind from §6.1.
- `people`: every eligible `person`; `wakes` is true when it has a `user_id`; the other fields take the §3.1 defaults.
  `ask` is true when there are two or more people.
- `modules`: `launch_alarm`, `goodnight`, `space`, `countdowns` and `weather` are true. `cameras`, `vacuum` and
  `room_sensors` are true if their role was picked (`room_sensors` follows `indoor_temperature`). Everything else is false,
  including `house_check` and `morrowdock`; the comfort schedule stays off until the person turns it on.

### 6.4 Output and reasons

Each role comes back as `{pick, confidence, ask, candidates}`. `candidates` holds the top 5 as
`{value, score, reasons, summary}`.

**`reasons`** are codes with parameters, so clients can translate them later:
- `in_area {area}`
- `label_hint {label}`
- `integration {name}`
- `can_set_volume`
- `heats_and_cools`, `heats_only`, `cools_only`
- `hourly_forecast`
- `only_one_found`
- `named_for_person {name}`
- `shared_calendar`
- `has_due_dates`
- `looks_like_coursework`
- `has_map`
- `battery_camera`
- `last_event_image`
- `doorbell_event`
- `same_device`
- `streamer_found`
- `picture_off`
- `user_account`
- negative codes: `is_a_tv`, `looks_like_group`, `unavailable`

**`summary`** is ready-made English in brand voice: at most three **positive** reasons joined with " · ", for
example "In Bedroom · Sonos · can set volume". The UI never shows the negative codes.

## 7. Stored form, revisions and migration

- **`.storage/flightday`** holds `{version: 1, revision, config}`.
- **Roles are stored as `{value, source, updated_at}`.** The values of `source` are:
  - `auto`: a suggestion the person accepted
  - `user`: the person changed it
  - `import`: it came from the wake v2 importer
- **`revision`** is an integer that goes up on every write. `config/update` must send `base_revision`; a mismatch
  returns `revision_conflict` with the current model.
- **Schema changes.** Within v1, changes are additive only: new optional modules and new role keys, which old
  clients ignore. A breaking change means `version: 2` plus a migration function in the integration; clients read
  `version` and show "Update Flight Day" for one they don't know.



## 9. Role definition changes

- **Added `ring_lights`.** This keeps v2's behaviour: the kitchen ramps through the countdown, and the bedroom lamp
  comes on at liftoff only on full launches.
- **Added:**
  - `thermostat_sensor` and `weather_feels_like` (fallbacks that already exist in the code)
  - `wake_rule_due` (generalises the Canvas-before-noon rule)
  - `people[].private_sources` and `people[].builder_desk` (generalise v2's "partner-only briefing filter")
  - `screens[].alarm` and `screens[].wakes_person` (replace v2 screen targeting and `launch_phone_<person>`)
  - `hidden` (replaces `ha.ignore`)
- **`indoor_temperature` entries** are `{temperature, humidity, area, weight}`.
- **`ai` is never pre-selected.**
