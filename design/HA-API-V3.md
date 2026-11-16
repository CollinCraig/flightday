# Flight Day HA API, contract v3 (FE-D2)

*Design lead, 14 November 2026. Binding for FE-H3, FE-H5–H10, FE-W4, FE-A3, FE-W6, FE-A5/A6 and FE-S2.*

- **What it covers:** everything the Flight Day integration (`custom_components/flightday`) exposes to clients, automations
  and the person.
- **Supersedes:** wake v2 (the YAML-package launch alarm) for every house except an existing v2 installation while it runs
  on `legacy_v2`.
- **The house config** referred to throughout is `ROLES.md` (FE-D1).
- **Inputs:** this contract builds in the FE-H8a screen-token spike against HA 2026.11.1. Its findings are in §1.


**Behaviour comes from v2.** Every v2 behaviour carries over unless §11 says it changed. Where this file says
"as v2", it means the v2 YAML package's behaviour.

---

## 0. Versioning

- **Contract numbers.** `flightday/info` returns `contract: 3` and `contract_minor`. Within 3.x, changes are additive only:
  - new entities, fields, actions, event types or enum values
  - clients ignore unknown fields and event actions
  - clients render an unknown enum value as "unknown"
- **Planned 3.1:** Smart Comfort (Labs, FE-H12) and AI (FE-H13).
- **Client compatibility is a capability level, never a version string** (the maintainer's decision: the public store
  release reads "1.0"):
  - Clients compile in an integer **`CLIENT_LEVEL`**: 1 = the G1 client, 2 = the switch-over client.
  - `flightday/info` returns **`min_client_level`** (integer, currently `2`). A client goes read-only and shows "Update
    Flight Day" **only when `CLIENT_LEVEL < min_client_level`**. A missing field means compatible.
  - **`app_version` is informational only.** It's shown in Settings and diagnostics. No gate or comparison may use it.
  - **Deprecated:** `min_client` (the version strings) stays in `flightday/info` for **one release only**. Clients must not
    read it.
- **Minimum HA version:** 2026.1, set in `hacs.json`. FE-H8 pins the exact versions on which the token-minting path (§1.2) has
  been verified. Outside that range, pairing is turned off and a Repairs issue explains why.

**Glossary: crew.** `config.people[]` (and `model.people`) is the home's **Crew**, as shown to people. Each entry is a
**crew member**. `crew` on the wire means **who wakes on a given launch**: `select.flightday_crew_<day>` (`everyone` or a
people id), and the `crew` list in launch events. Field names don't change: `people` stays `people`.

**Pinned HA versions.** Token minting (§1.2) is verified first on **2026.11.1**. The legacy house runs pinned at 2026.11.1 (by
digest, with matter-server pinned alongside) until FE-H14 is done.

## 1. Principals and authorization

### 1.1 Who calls

| Principal | How it signs in | Typical client |
|---|---|---|
| **admin** | HA OAuth (or the HA UI) as an admin user | The owner's iPhone or Mac in setup, the HA config flow |
| **user** | HA OAuth as a non-admin person | A household member's iPhone, Mac or browser |
| **screen** | A token for **that screen's own HA user**: one dedicated, non-admin, local-only user per screen, in group `system-read-only`, created at approval and deleted at removal (§1.2; FE-H8 review H1) | Paired panels, TVs, Apple TV and kiosk browsers |
| **system** | Automations, scripts, voice, or the HA UI calling `flightday.*` services (`context.user_id` is null or belongs to a non-screen user) | — |

### 1.2 Screen identity and tokens (FE-H8a, amended by the FE-H8 security review, H1)

- **One HA user per screen.** At approval the integration creates a dedicated user with:
  - `hass.auth.async_create_user`;
  - the name **"Flight Day screen · <screen name>"**;
  - no credentials (it can't log in with a password);
  - `local_only: true`, group **`system-read-only`**, and never admin.

  It then mints that user's long-lived access token through HA's internal refresh and access-token APIs, and stores
  `user_id → screen_id` (primary) and `refresh_token_id → screen_id` (audit).
- **Why one user per screen:** with one shared user, a screen could mint more tokens that would outlive its removal, and
  revoke other screens' tokens. With its own user, everything a screen can mint dies with that user.
- **Never mint screen tokens from the approving admin's session.** The admin-session `auth/long_lived_access_token` command
  mints an **admin** token. That path exists only as an explicit Advanced fallback (§7.4).
- **Screen identity** comes from `connection.user.id` through the user → screen map, cross-checked against the stored
  refresh token. A screen never claims an id in a request. A connection from a Flight Day screen user with no map entry is
  refused (`unauthorized`).
- **Self-minted tokens.** HA lets any non-admin user mint its own tokens, so a screen can do that too. Such tokens act as the
  same screen, with the same read-only scope, and **die when the screen is removed**.
- **Removing a screen** (`screen/remove`, Remove device in HA, or revoke on the approve page):
  1. delete the screen's HA user, which deletes all its refresh tokens, including self-minted ones;
  2. delete its device and entities;
  3. drop its prefs and browse cache.

  The screen's next request fails authentication, and it returns to onboarding step 1 with "This screen was removed from
  Flight Day". Removal is the only way to revoke; there's no per-token revoke for screens.
- **Uninstalling the integration** deletes every mapped screen HA user and all its tokens, including self-minted LLATs,
  then removes `flightday.screens`, `flightday_secrets` and `flightday_tv`. Startup and uninstall also sweep orphan users
  named exactly `Flight Day screens` or with the exact prefix `Flight Day screen · `, only when credential-less,
  non-admin, non-owner and in exactly `system-read-only`. Other users are preserved.
  **Disabling or unloading keeps screen read access and credentials.** Remove the entry to revoke everything.
- Self-mint audit handles are dropped on revocation and stale handles are pruned on reconciliation.
- **Renaming a screen** renames its HA user.
- **Automatic issue and rotation (no person step).** Rotation can never lock a screen out:
  - **Pairing** issues the first credential.
  - **When the client rotates:** on the first launch after an app install or upgrade, and every 90 days, it calls
    `flightday/screen/rotate {rotate_id}`. `rotate_id` is a client-generated UUID, kept until the rotation completes.
  - **The server** mints a new token for the same screen user and returns it once. It records it as the screen's **pending**
    token (refresh-token handle only; the token itself is never stored).
  - **Retirement of the old token** happens only when **any connection first authenticates with the pending token**. That
    proves the client has it. Then the old refresh token is deleted immediately and the rotation is complete. **There is no
    timer that deletes the old token on its own.**
  - **If the response is lost:** the client still holds the old token and calls `rotate` again with the **same `rotate_id`**,
    or a new one on a later launch. The server **revokes the unused pending token and mints a fresh one** (re-mint). Nothing
    is stored for replay. There's at most one pending token per screen, and a new `rotate` always replaces it.
  - **Expiry:** a pending token unused for **24 h** is revoked. The old token stays valid, the rotation simply didn't happen,
    and the client retries on its next launch.
  - **Security note:** rotation is hygiene, not revocation. Revocation is removal (above), and it deletes the screen user
    with every token, pending ones included.
- **Limits:** at most **32 paired screens** per house (`too_many_screens`). People see these users in HA → People → Users.
  The settings docs say what they are and that removing a screen in Flight Day removes its user.
- **Clients signed in as a person** (iPhone, Mac) get a screen id through `flightday/screen/register`. Their identity is
  their own HA user plus that connection's refresh token. No extra user is created.
- **Residual (HA behaviour Flight Day can't project away):** HA's `get_states` and `subscribe_entities` let any
  authenticated user, screen users included, read **every entity's state and friendly name** in the house. Flight Day's
  projections (§6) limit what Flight Day itself hands a screen, not what HA serves.
  - **Consequence:** a paired screen should be treated as able to *see* the whole house's states, but to *control* only its
    scope.
  - **Mitigations:**
    - local-only users;
    - one user per screen, revocable;
    - no admin rights;
    - control only through `flightday/control`.
  - **A future option, not in 3.0:** entity-level read policies for screen users, if HA exposes a supported API for them.
- **Screen users are local-only.** Paired screens don't work remotely. That's intended: phones sign in as people.
- **Migration from the earlier shared-user design:** pre-release, staging only. On upgrade, the integration deletes the old
  shared "Flight Day screens" user (and with it every token) and marks its screens `repair_needed`. Those screens show "Pair
  this screen again" and re-pair through §7. Each keeps its `screen_id`, settings and prefs, because the approve page offers
  "Re-pair <name>". No shared-user token is carried forward.

**Native service residual (FE-H8g / M-C).** HA script services do not enforce
read-only permission. Every native service call from a mapped screen user triggers
quarantine and token revocation; script starts receive system `script.turn_off`.
Logbook and Repairs name the screen/service at most once per minute per screen.
First effects can race cancellation; native `turn_off` cannot be undone. Before
switch-over, audit house scripts/chains with non-entity effects and put
`{{ context.user_id is none or context.user_id not in <screen user ids> }}` first.
Admin-only `flightday/screens/user_ids` returns `{"user_ids": [...]}` for this
runbook guard; refresh after pairing/re-pairing. IDs never enter entity state.
The leading guard does not prevent cancellation; this remains an HA residual risk.

### 1.3 Authorization matrix

| Operation | admin | user | screen | system |
|---|---|---|---|---|
| `flightday/info`, `flightday/model` (§6 projection), `flightday/subscribe`, `flightday/history/mornings` | ✓ | ✓ | ✓ (redacted) | — |
| `flightday/media/browse`, `media/favorites`, `vacuum/rooms` (§1.4) | ✓ | ✓ | ✓ (scope-checked) | — |
| `flightday/action` (§5.4) | ✓ | ✓ | ✓, with `set` keys limited to §5.4 | — |
| `flightday/control` (§1.4) | — (call HA services directly) | — | ✓ under `screens[].control` | — |
| `flightday/screen/register` | ✓ | ✓ | — (already registered) | — |
| `flightday/screen/heartbeat`, `screen/prefs/get`, `screen/prefs/set` (own screen) | ✓ | ✓ | ✓ | — |
| `flightday/screen/rotate` (own credential) | — | — | ✓ | — |
| `flightday/tv/test_picture`, `flightday/tv/set_psk` | ✓ | — | — | — |
| `screen/prefs/*` for another screen, `screen/remove`, `roles/suggest`, `config/update`, `pair/*` | ✓ | — | — | — |
| `flightday.*` HA services (§3) | ✓ | ✓ | **✗** `unauthorized`: screens use `flightday/action`, so the integration knows who pressed | ✓ |
| Writing integration entities directly (`time.set_value` and similar) | ✓ | ✓ | ✗ (the read-only group refuses it) | ✓ |

### 1.4 `flightday/control`: house control for paired screens

Screens are read-only HA users. To toggle a light or pause media, they ask the integration. The integration checks the
policy below, then calls the service with a system context whose `parent_id` links to the request, so the logbook shows
"Kitchen turned on · Bedroom TV".

**Scope, from `screens[].control`:**
- `none`: nothing.
- `room`: entities in the screen's area, plus:
  - the role entities its own features use (`sleep_speaker` and `alarm_speaker` for a bedroom screen);
  - **its own TV**: `screens[].tv` and that `tvs[]` entry's `remote` and `streamer`.

  The TV binding is explicit, set at approval (ROLES §3.3 `tv`). It's never inferred from the area at request time.
- `house`: every entity Flight Day lists (§6 `lists`).
- Never anything in `hidden`.

**Allowed calls.** Anything else returns `policy_denied`.

| Domain | Services | Extra rule |
|---|---|---|
| `light` | `turn_on` (brightness_pct, transition), `turn_off`, `toggle` | **Warm rule:** colour fields are stripped. When the light supports colour temperature, the integration sets `color_temp_kelvin` to the entity's `min_color_temp_kelvin`. **Light groups** (an `entity_id` attribute listing members) are allowed only when every member is in scope; the warm rule then applies to the group call |
| `switch` | `turn_on`, `turn_off`, `toggle` | Only switches in `lists.lights` (§6). **Climate- or security-adjacent switches are never in that list, so screens can never toggle them** |
| `scene` | `turn_on` | **The integration applies the scene itself**, member by member, so scope and warm rules hold. The scene must meet all three conditions:<br>• its stored states are readable (UI or YAML scenes, platform `homeassistant`);<br>• **every member** is in the screen's scope, and only `light`, `switch` or `media_player` (on, off, volume, source);<br>• light colours are replaced by the warm rule.<br>Vendor scenes with unreadable contents, such as bridge scenes, are refused (`policy_denied`, reason `scene_opaque`). People can still run them from HA or an app signed in as a person |
| `media_player` | `media_play`, `media_pause`, `media_play_pause`, `media_next_track`, `media_previous_track`, `volume_set`, `volume_mute`, `turn_on`, `turn_off`, `select_source`, `play_media` | `play_media` accepts only a `media_content_id` that **this screen** received from `browse_media` on **that player** within the last 10 minutes. The integration keeps a per-screen cache of browse results. **Player groups and join/unjoin are not allowed** |
| `remote` | `send_command`, `turn_on` | Only the `remote` of a TV in `tvs`. On a `room` screen, only its own TV |
| `climate` | `set_temperature`, `set_hvac_mode` | Only the `thermostat` role, at most one write per 5 s per screen, and each one is logged with the screen's name. **Off → Heat or Cool is allowed only here**, as a person tapping a mode on a paired screen, or as a person principal calling climate services with their own HA permissions. See "Off is sacred" below |
| `flightday` | `tv_picture` `{on: bool}` | **Own TV only** (`screens[].tv`), and only when its `tvs[]` entry has `bravia_picture_off`. Ownership and fail-closed rules from §9.10 apply. **Throttle by value, not by intent:**<br>• a request with the **same** `on` value as the screen's previous request is limited to 1 per 20 s (this covers the night re-assert);<br>• a **change** of value (on→off when the controls hide, off→on when they show) is always allowed, at most 1 per 2 s, so the bedroom goes dark immediately.<br>There's no `reassert` flag |
| `vacuum` | `start`, `pause`, `return_to_base`, `locate`, and room cleaning as `{domain: vacuum, service: clean_rooms, data: {rooms: [ids]}}`. The integration's adapter turns that into the vendor command | Only the `vacuum` role. Room ids must come from the adapter's own room list. Raw `send_command` is never accepted from screens. Without an adapter, `clean_rooms` returns `policy_denied` (`no_adapter`) |

**Reads that go with control.** Paired screens can't call HA's own browse commands with useful scope, so these
integration commands provide what the control rules require. Screens, users and admins may all call them. A screen gets only
entities in its scope (`out_of_scope` otherwise).

| Command | Request | Result | Notes |
|---|---|---|---|
| `flightday/media/browse` | `{entity_id, media_content_type?, media_content_id?}`. Omit both to get the player's root | HA's **BrowseMedia** shape, unchanged: `{title, media_class, media_content_type, media_content_id, can_play, can_expand, thumbnail, children: [ …same, no grandchildren… ]}`. One level per call, as in HA. At most 200 children, with `truncated: true` when more were cut | **Fills the per-screen play cache.** Every returned item with `can_play: true` (and the node itself, if playable) is cached for that screen and player for 10 minutes. `play_media` through `flightday/control` accepts only cached items (`media_not_browsed`). Thumbnails are HA's own proxy paths; clients fetch them with their token |
| `flightday/media/favorites` | `{entity_id}` | `{items: [{title, media_content_type, media_content_id, thumbnail}], source: "favorites" \| "root", truncated}` | A shortcut for the Favourites row. It finds the player's favourites node (for example Sonos's `favorites` content type, or a child titled "Favorites"). Without one, it returns the playable top-level items (`source: root`). It **fills the cache** in the same way |
| `flightday/vacuum/rooms` | `{entity_id}` (must be the `vacuum` role) | `{adapter: "roborock" \| null, map: "image.…" \| null, rooms: [{id, name, area_id}], as_of}` | **Room discovery comes from the adapter's own room list**, cached and refreshed when the adapter sees a map change.<br>• `id` is a string, for example `"16"` for a Roborock segment.<br>• Duplicate names get " 2" and so on ("Bedroom", "Bedroom 2").<br>• `area_id` is a best-effort case-insensitive name match to an HA area, else null.<br>• Without an adapter: `{adapter: null, rooms: []}`, and `clean_rooms` returns `no_adapter`.<br>• `clean_rooms` accepts only ids from this list |

**Favourites aren't in `model.lists`.** They're per player, can be long, and change outside Flight Day, so clients fetch
them with `media/favorites` when the speaker card opens, and again after 10 minutes. Vacuum rooms aren't in the model either:
call `vacuum/rooms` when the vacuum card opens.

**Legacy integration-owned actions:** on the legacy house only, explicit comfort and house-check gestures use `flightday/action {action, data}`. The normative action table, guards and Off rules are in §11 (Guarded comfort bridge).

**Climate and Off (owner decision, the maintainer, 14 Nov 2026):** a person's explicit Heat or Cool through the climate row above (throttled, logbook entry naming the screen) may end a thermostat Off, because it is a deliberate manual action, like Resume. Automatic and indirect resumes are forbidden: no automation, schedule, scene, script side effect or comfort action other than a person's `comfort_resume` (§11).

- **Not allowed in v3.0:** scripts, locks, covers, alarm panels and todo writes.
- **"Off is sacred": no automated path turns a thermostat on from Off.** The paths that can never do it:
  - `flightday.*` services;
  - the comfort schedule (`skipped_off`);
  - Smart Comfort, which needs an explicit Resume;
  - AI plans (rule-checked and rejected);
  - check actions (climate is excluded from that allow-list);
  - lines, automations reacting to Flight Day events, and demo replay.

  `flightday/control` is callable only by paired-screen tokens, and screens send it only on a user gesture. AI and agents have
  no screen token and no path to it. FE-H8's security review checks this list.
- **Camera views** need only read access (`camera_proxy`), so screens already have them.

---

## 2. Entities

**Ids.** Default entity ids are `<domain>.flightday_<key>`. People can rename entities, so **clients look up entities only
through `model.entities[key]`**, never by literal id. All entities have unique ids and restore their state across restarts.

### 2.1 House device "Flight Day"

| Key | Platform | Values | Default | v2 equivalent |
|---|---|---|---|---|
| `alarm_enabled` | switch | — | on | `input_boolean.launch_alarm_enabled` |
| `wake_<day>`, where `<day>` is one of `mon tue wed thu fri sat sun` (short form in keys and entity ids; the v2 helpers use full day names) | time | — | 07:00 Mon–Fri, 08:30 Sat–Sun | `input_datetime.launch_time_<day>` |
| `alarm_<day>` | switch | — | on Mon–Fri, off Sat–Sun | `input_boolean.launch_alarm_<day>` |
| `bedtime_<day>` | time | **The night before that day's wake. A target only; never an action** | wake − 8 h | `input_datetime.bedtime_<day>` |
| `up_by_<day>` | time | 00:00 means not set | 00:00 | `input_datetime.up_by_<day>` |
| `crew_<day>` | select | `everyone` plus each `people[].id` | `everyone` | `input_select.launch_crew_<day>` (`both` / person keys) |
| `wake_override` | datetime | unknown means none. Replaces that date's wake **just once** | unknown | `input_datetime.launch_override` |
| `clear_override` | button | — | — | — |
| `snooze_minutes` | number | 3–20, step 1 | 10 | `input_number.snooze_minutes` |
| `snooze_window` | number | 0–120 min, step 5 (0 means no snoozing) | 30 | `input_number.snooze_window` |
| `ready_lead` | number | 0–120 min, step 5 | 45 | `input_number.launch_ready_lead` |
| `sleep_volume` | number | 0–100 | 20 | `input_number.sleep_volume` |
| `alarm_max_volume` | number | 0–100 | 30 | `input_number.alarm_max_volume` |
| `day_volume` | number | 0–100. Captured at Goodnight, restored at I'm up | 25 | `input_number.launch_day_volume` |
| `sleep_sound` | select | `Thunderstorm`, `Rain`, `Off` (more may be added) | `Thunderstorm` | `input_select.sleep_sound` |
| `sleep_timer` | number | 0–240 min, step 5 (0 means off) | 0 | `input_number.sleep_timer_minutes` |
| `time_format` | select | `12h`, `24h`, `both` | `12h` if the HA country is US, CA, AU, NZ, PH, IN, PK, EG or SA; else `24h` | `input_select.time_format` |
| `briefing_hours` | select | `1`, `2`, `3`, `noon` | `2` | `input_select.briefing_hours` |
| `sleep_mode` | binary_sensor | on means night | off | `input_boolean.sleep_mode` (now read-only; changed through actions) |
| `sleep_scope` | sensor (enum) | `house`, `bedroom` | `house` | `input_select.sleep_scope` |
| `launch_state` | sensor (enum) | `idle`, `countdown`, `ringing`, `snoozed`, `up`, `scrubbed` (as v2) | `idle` | `input_select.launch_state`. **Attributes = the §6.3 launch object** |
| `next_liftoff` | sensor (timestamp) | Attributes: `day`, `crew`, `armed`, `override`, `quiet_ready` | — | (derived) |
| `last_morning` | sensor | State = outcome (`up`, `scrubbed`, `timeout`). Attributes: `id`, `crew`, `liftoff`, `up`, `snoozes`, `by`, `deadline` | — | `input_text.launch_last` |
| `problem` | binary_sensor (`problem`) | on when something needs attention. Attribute `issues` mirrors §6 `issues` | off | — |
| `comfort_schedule` | switch | — | **off** | `input_boolean.comfort_schedule_enabled` |
| `temp_night`, `temp_wake`, `temp_day` | number | 50–90 °F, step 1, or 10–32 °C, step 0.5, following the thermostat's unit | 68 / 71 / 70 °F (20 / 21.5 / 21 °C) | `input_number.{night,wake,day}_temperature` |
| `day_starts` | time | — | 09:00 | `input_datetime.day_temperature_time` |
| `comfort_status` | sensor (enum) | `off`, `night`, `wake`, `day`, `skipped_off`, `skipped_mode`, `skipped_unavailable`, `held` | `off` | `sensor.comfort_status` (schedule part only) |

- **No thermostat role:** the comfort entities show unavailable.
- **Retired from v2:**
  - `countdown_minutes` (the countdown stays a fixed 10 minutes in v3.0)
  - the `launch_phone_*` booleans (now `screens[].wakes_person`)
  - `night_climate_enabled` / `wake_climate_enabled` (already retired in 1.6.1)
  - every `input_text.launch_*` scratch helper (now internal state, exposed through the §6.3 launch object)

### 2.2 Per-screen device "Flight Day · <screen name>" (area = the screen's area)

| Key | Platform | Values |
|---|---|---|
| `screen_<id>_state` | sensor (enum) | `day`, `night`, `alarm`, `ambient`, `offline` (no heartbeat for 180 s) |
| `screen_<id>_night` | select | `dark`, `dim`, `stay_on`. Writes `screens[].night` |
| `screen_<id>_alarm` | switch | Writes `screens[].alarm` |
| `screen_<id>_identify` | button | The screen shows "This is <name>" for 10 s. **Refused for bedroom-area screens while `sleep_mode` is on** (`quiet_hours`) |

---

## 3. Services (`flightday.*`)

**Who may call them:** admin, user and system. Screens get `unauthorized` (§1.3).

**Responses.** Every service supports an optional response:
- `{result: "ok" | "noop" | "denied", launch: <§6.3>, reason?}`
- An action that isn't allowed in the current state returns `noop` and changes nothing. This keeps v2's rule that double
  presses from two devices are harmless.
- Invalid input raises a `ServiceValidationError` whose `translation_key` is one of §10.

| Service | Fields | Allowed in | Does (§9 has the detail) |
|---|---|---|---|
| `goodnight` | `sound?` (a `sleep_sound` option), `timer_min?`, `scope?` (`house` by default, or `bedroom`), `by?` | any state | §9.6. Returns `tomorrow` |
| `snooze` | `by?` | `countdown`, `ringing` | §9.3. `denied` comes back with `deadline` and `deadline_reason` |
| `up` | `by?` | `countdown`, `ringing`, `snoozed` | §9.4 |
| `scrub` | `by?` | `countdown`, `ringing`, `snoozed` | §9.4 |
| `advance` | `minutes?` (1–9) or `now?: true`, `by?` | `countdown` | §9.2 |
| `back_to_bed` | `by?` | `up`, before 12:00 local | §9.5 |
| `wake_now` | `by?` | any state | Ends the night for the house. During a launch it behaves like `up`. Otherwise it turns `sleep_mode` off, sets `sleep_scope: house` and emits `wake_now` |
| `set_override` | `at` (datetime or null) | any state | null clears the override |
| `test_alarm` | `seconds` (30–600, default 120), `screens` (list of screen ids, required), `by?` | `idle`, and only while `sleep_mode` is off | §9.8 |
| `register_integration`, `unregister_integration` | INTEGRATIONS §4.4 | any | Third-party integrations: they appear in Settings → Integrations as `modules.x_<id>` |
| `post_line`, `clear_line` | INTEGRATIONS §4.2 | any | Briefing, Home and Night lines from a registered source |
| `report_check`, `clear_check` | INTEGRATIONS §4.3 | any | House check items, with an optional allow-listed action |

`by` names the pressing device or source (§4.1). For services, a missing `by` means `user:<user_id>`, or `ha` when there's
no user.

---

## 4. Events

### 4.1 Bus event `flightday` (v3)

**Fields on every event:**
- `v: 3`
- `action`
- `alarm_id`: the local ISO time of the **original** wake, for example `"2026-11-16T07:00"`. It stays the same across
  snoozes. It's null for `goodnight`, `wake_now` and `ping`.
- `seq`: increases with every event for one alarm. Clients deduplicate on (`alarm_id`, `seq`).
- `test`: boolean.
- `by`: a screen id, `ha`, `timeout`, `input` or `user:<user_id>`.

| `action` | Extra fields | Screens do (as v2) |
|---|---|---|
| `launch_sequence` | `launch_at` (ISO with offset, T−0), `kind` (`first`, `relaunch` or `final`), `duration_s` (600 or 60; tests use their `seconds`), `scene_from` (0 or 0.8), `crew` (list of people ids), `quiet` (bool), `bedroom` (`full`, `gentle` or `silent`), `deadline`, `deadline_reason` (§9.1 object), `snoozes`, `can_snooze`, `screens` (screen ids), `audio_screens` (the screens that play the alarm audio themselves, §9.1), `advanced` (bool) | Start or update the countdown; idempotent on (`alarm_id`, `launch_at`). Screens not listed in `screens` ignore it |
| `wake` | `launch_at`, `kind`, `deadline`, `snoozes`, `can_snooze` | Sync only, while a countdown for this `alarm_id` is running. Liftoff follows the screen's own corrected clock. Otherwise open the ringing briefing |
| `snooze` | `until` (count start), `launch_at` (exactly `until` + 60 s), `snoozes`, `deadline`, `final` (bool) | Go to snoozed |
| `snooze_denied` | `deadline`, `deadline_reason` | "No more snoozes · up by 8:15 AM" for 4 s on the screen whose id matches `by`, and on alarm screens |
| `up` | `up_at`, `snoozes` | Stop alarm audio; header "Up 7:52 AM"; focus Done |
| `scrub` | — | Back to night: "Scrubbed · alarm off today" |
| `back_to_bed` | `screens` (bedroom-area screen ids), `sound` | Bedroom screens go to night; everything else stays in day mode |
| `goodnight` | `scope`, `sound`, `sound_url`, `audio_screens`, `volume`, `timer_min`, `tomorrow: {launch_at, crew, quiet, quiet_ready, armed, deadline_preview}` | Night mode. A screen named by `sleep_sound_on` plays `sound_url` |
| `wake_now` | — | End night mode |
| `wake_delayed` | `wake_at`, `previous`, `state_before` | A running wake (`state_before` of `countdown`, `ringing` or `snoozed`): back to night, quietly, with "Wake delayed to {time}" in the night palette on bedroom screens. Inactive: update the next-wake line only |
| `wake_cancelled` | `date`, `state_before`, `next_wake` | Update the next-wake line. A running wake also gets `scrub` first (§9.11) |
| `ping` | — | Nothing (diagnostics) |
| `ready` | `version` | Fired once when the config entry has loaded. Extension examples register on it (INTEGRATIONS §4.7). It isn't mirrored to v2 |

### 4.2 Delivery: `flightday/subscribe`

Non-admin users can't subscribe to custom bus events (FE-H8a: 19 allow-listed types; `flightday` and `subscribe_trigger`
are refused). **Every client gets events and model updates through `flightday/subscribe`**, which the integration
pushes with `connection.send_event`:

```json
→ {"id": 7, "type": "flightday/subscribe", "include": ["model", "launch", "events"]}
← {"id": 7, "type": "result", "success": true, "result": null}
← {"id": 7, "type": "event", "event": {"kind": "snapshot", "model": {…}, "launch": {…}}}
← {"id": 7, "type": "event", "event": {"kind": "event", "event": {"v": 3, "action": "snooze", …}}}
← {"id": 7, "type": "event", "event": {"kind": "launch", "launch": {…}}}
← {"id": 7, "type": "event", "event": {"kind": "model", "revision": 43, "model": {…}}}
```

- **Projection:** model updates carry the caller's projection (§6.1).
- **Launch updates** arrive whenever the §6.3 launch object changes.
- **Ordering:** for one alarm, events reach a connection in `seq` order.
- **Entity states:** clients may still use `subscribe_entities` or `subscribe_events: state_changed`, which are allowed for
  read-only users, to follow states such as lights.
- **The bus event** is still fired for admin tools and automations: a `platform: event` trigger on `flightday` works as
  usual.

---

## 5. Websocket commands

All commands need an authenticated connection. §1.3 says who may call each one.

### 5.1 Read

| Command | Request | Result |
|---|---|---|
| `flightday/info` | — | `{contract: 3, contract_minor: 0, version: "1.0.0", min_client_level: 2, min_client: {…deprecated…}, legacy_v2: false, principal: "admin" \| "user" \| "screen", screen_id: "scr_…" \| null, pairing: true, switch_state: null, capabilities: {wake: ["delay", "cancel", "launch_set"]}}` |<br>• **`switch_state`**, legacy house only, `null` elsewhere: `installed`, then `shadow`, then `engine_live`, then `live`, then `final` (§11). It's set by the switch-over tool. `engine_live` means the v3 engine owns the house while screens stay on their legacy path; a house client stays in Legacy mode for every value except `live` and `final` (including values it doesn't recognise). `final` comes from the option `switch_final` at P7 close<br>• **`min_client_level`** (integer): clients go read-only only when their compiled `CLIENT_LEVEL` is lower. A missing field means compatible. `min_client` is **deprecated**, kept one release, and must not be read (§0)<br>• **`capabilities.wake`**, per caller: the wake actions this caller may use (`delay` = `wake_delay`, `cancel` = `wake_cancel`, `launch_set` = `wake_set`). On the legacy house, a feature is listed only when its house script is installed. Clients show a wake control only when its feature is listed and never infer it from entity ids. The model's `capabilities` object (§6) covers house features, not these |
| `flightday/model` | — | The §6 model, in the caller's projection |
| `flightday/subscribe` | `include?` (default all three) | §4.2 |
| `flightday/media/browse`, `flightday/media/favorites`, `flightday/vacuum/rooms` | §1.4 "Reads that go with control" | §1.4 |
| `flightday/history/mornings` | `days?` (1–14, default 7) | `[{id, crew, liftoff, up, snoozes, outcome, by, deadline, goodnight_at, bedtime_target}]`, newest first. Replaces v2's history reads. Nights recorded before v3 return `bedtime_target: null` and the client says "target not recorded" |

### 5.2 Screens

| Command | Request | Result |
|---|---|---|
| `flightday/screen/register` | `{client_id, name, kind, platform, app_version, area?}`. `client_id` is a stable per-install UUID | `{screen}`. Idempotent per `client_id` and user. Binds the screen to this refresh token |
| `flightday/screen/heartbeat` | `{state, app_version, contract: 3, foreground, last_input_s}` | `{}`. Send every 60 s; the screen counts as offline after 180 s.<br>• `state`: `day`, `ambient`, `night` or `alarm`.<br>• `foreground` (bool): Flight Day is the app in front on that device.<br>• `last_input_s`: whole seconds since the last touch, key or remote input on that device while Flight Day was in front (capped at 86 400; `null` if unknown). The last two are additive in 3.0; older clients omit them. There's no `credential` field here: the principal comes from authentication, and the switch-over `credential` report lives on the hub screen heartbeat (§11) |
| `flightday/screen/prefs/get` / `set` | `{screen_id?, prefs?, if_absent?}`. `prefs` is an opaque client object of at most 16 KB (Home tile order, Ambient mode, theme…) | `get`: `{prefs}`. `set`: `{prefs, applied}`. **Replaces wallhub `screens[id]`**.<br>• **`if_absent: true`** stores `prefs` only when this screen has none stored yet. Then `applied: true`. Otherwise it's `applied: false` and the existing prefs are returned unchanged. That makes the G10 import safe to repeat.<br>• **Night derivation on import.** When an applied `set` contains the legacy hub keys `nightLook` / `nightBehavior` (the G10 verbatim import), the server derives `config.screens[].night` (ROLES §3.3) by the SWITCH-OVER §3.5 rule: black and off become `dark`, clock becomes `dim`. It's stored with `source: import`, and it **never overrides** a value an admin has since set (`source: user`). Without those keys, prefs stay opaque and nothing is derived |
| `flightday/screen/rotate` | `{rotate_id}` (screen principal; a UUID) | `{access_token, rotate_id}`, returned once. It becomes the pending token. The old token is deleted only when the pending one is first used. Repeating it (same or new `rotate_id`) revokes the unused pending token and re-mints. An unused pending token expires after 24 h (§1.2) |
| `flightday/screen/remove` | `{screen_id}` | `{}`. **Deletes the screen's HA user**, so all its tokens die, and removes its device, entities, prefs and cache (§1.2) |

### 5.3 Config (admin)

| Command | Request | Result |
|---|---|---|
| `flightday/tv/test_picture` | `{media_player}` (admin) | Picture off for 5 s, then restore, following §9.10 ownership. **Refused** under the §9.10 "TV test guard": `tv_off`, `tv_in_use` or `quiet_hours`. Reads (`getPowerStatus`, `getPowerSavingMode`) follow the same guard for the bedroom TV at night |
| `flightday/tv/set_psk` | `{media_player, psk}` (admin) | `{}`. Write-only; the PSK is never returned (§9.10). `psk: null` deletes it |
| `flightday/roles/suggest` | `{roles?: [names]}` | `{home, rooms, people, modules, roles: {<role>: {pick, confidence, ask, candidates}}}`, per ROLES §6 |
| `flightday/config/update` | `{base_revision, patch, accepted?, mark_setup_complete?}`. `patch` is a JSON merge patch (RFC 7386) over the config's API form. `accepted` is a list of role names (below). `mark_setup_complete: true` sets `model.setup_complete` | `{revision, model}`, or an error: `revision_conflict` (with the current model), `invalid`, `unknown_*`, `unsupported_entity`, `duplicate`, `module_requirements`, `legacy_disabled` |

**Provenance (`source`) on write:**
- A role listed in `accepted` is stored as **`source: auto`** only when its new value equals the integration's **current
  suggestion** for that role, as `roles/suggest` would return it now. The server checks this; it never trusts the client.
  If the value doesn't match, the role is stored as `user`.
- Any other changed role is stored as **`source: user`**.
- `import` is set only by the importer (FE-H14).

**What the values mean:**
- `auto`: the value came from the engine and no person decided it. Skip, or a high-confidence suggestion passed through
  unchanged.
- `user`: a person chose or confirmed it. That includes confirming a low-confidence (`ask: true`) pick in S6.

The integration **never changes a role silently**, whatever its source. When suggestions change for an `auto` role, for
example because a new thermostat appeared, it raises a notice ("New thermostat found · review"). The person decides.

**`model.setup_complete`** (boolean) replaces the revision heuristic for "first screen in a house". It's set by:
- `config/update` with `mark_setup_complete: true`, which onboarding S6 sends on both Looks right and Skip;
- submitting form 2 of the HA config flow;
- the importer.

It's never cleared.

**Re-normalisation after a merge.** RFC 7386 treats `null` as "remove this key", but the API form requires every key.
So the integration applies the merge, then re-normalises:
- A role that was removed, or patched to `null`, becomes its unset value: `null` for single roles, `[]` for list roles.
  It's stored with `source: user`.
- `goodnight_off` becomes `{lights: "none", switches: [], media: "none", except: []}`, and `weather` becomes
  `["open_meteo"]`.
- Removing a required non-role key (`home`, `modules` and so on) is `invalid`.
- Unknown keys and invalid values are still rejected (`invalid` with a pointer).

### 5.4 Actions and control

`flightday/action`:
- **Request:** `{action, data}`.
- **Actions:** `goodnight`, `snooze`, `up`, `scrub`, `advance`, `back_to_bed`, `wake_now`, `set_override`,
  `test_alarm`, `set`, **`wake_delay`**, **`wake_cancel`** (§9.11), **`wake_set`** (the launch alarm, below).
- **Data and results** are the same as §3.
- **`by`:** for screens, the integration sets it to the caller's screen id. For people, it's their registered screen id, or
  `user:<id>`.

`set` changes one integration setting: `{action: "set", data: {key, value}}`.
- **Screens may set these keys:**
  - the schedule: `wake_<day>`, `alarm_<day>`, `bedtime_<day>`, `up_by_<day>`, `crew_<day>`, `alarm_enabled`
  - night and sound: `sleep_sound`, `sleep_timer`, `sleep_volume`, `alarm_max_volume`
  - display: `briefing_hours`, `time_format`
  - comfort: `comfort_schedule`, `temp_night`, `temp_wake`, `temp_day`, `day_starts`
  - their **own** `screen_<id>_night` and `screen_<id>_alarm`
- **People** may set any key.
- **Values** are validated against the entity's own range or options (`invalid`).

**`wake_delay` and `wake_cancel`** (moving or cancelling the wake from bed, on TVs, the panel, phones and Siri; §9.11):

| Action | Data | Who | Result |
|---|---|---|---|
| `wake_delay` | Exactly one of `minutes` (integer 5–240; added to the **effective wake**, not to now) or `at` (`HH:MM` local on the relevant wake date, which never rolls over, or ISO with `T` and an explicit offset). Optional `force` (bool; bypasses **only** the up-by check) and `dry_run` (bool) | People, admins, and **screens with `alarm: true`** (bedroom screens included; that's the main use). Other screens get `unauthorized` | `{ok: true, wake_at, previous, state_before, ran: [...], warnings: [...]}` or `{ok: false, code, message}` |
| `wake_cancel` | `{scope: "today"}` (the only value in 3.0), optional `dry_run` | Same | `{ok: true, cancelled: <alarm_id or date>, state_before, next_wake, ran, warnings}` or `{ok: false, code, message}` |
| `wake_set` | `{date: "YYYY-MM-DD" (today or tomorrow), time: "HH:MM", dry_run}`. Sets that date's one-time wake **earlier** for a confirmed launch alarm; the only earlier path. Checks and codes are below | Same | `{ok: true, date, alarm_at, replaces}` or `{ok: false, code, reason, message}`, where `reason` is a deprecated alias of `code` (always equal, one release only; clients read `code`). A dry run returns the same shapes and writes nothing |

- **Identity and limits.** `by` is always the caller's screen id, or `user:<id>`. At most **1 call per 10 s per screen**.
  Each successful call writes one logbook line naming the screen, in the shared time format: "Flight Day: wake delayed to
  10:45 AM (Bedroom TV)" or "Flight Day: today's wake cancelled (Bedroom TV)".
- **Serialised per house.** A second delay, cancel or set while one is running gets `busy`. Clients serialise their own calls.
- **`dry_run`** validates and returns the predicted `wake_at` (or `next_wake`), `ran: []` and the predicted `warnings`. It
  writes nothing, emits nothing and logs nothing, and it still honours `busy`.
- **Error codes** are the same as the house-script contract: `invalid_args`, `no_wake`, `too_soon`, `too_far`,
  `after_up_by` and `busy` (§10). Clients branch on `code`, never on `message`.

**`wake_set`** (the launch alarm: one dated wake, set **earlier**, after a person confirms it; normative here). The
launch-viewing card decides when to offer it. This action is the only write.
- **Data:** `date` (`YYYY-MM-DD`, today or tomorrow in house local time), `time` (`HH:MM`), `dry_run` (bool).
- **Effective wake** for `date` = the `wake_override` if it is set for that date, else that weekday's `wake_<day>`.
- **Result:**
  - success: `{ok: true, date, alarm_at, replaces}`. `alarm_at` is local ISO with offset. `replaces` is the same-date
    override it overwrites, as `HH:MM`, or null;
  - refusal: `{ok: false, code, reason, message}`. **`reason` is a deprecated alias of `code`**, always equal to it, kept
    for one release only. Clients read `code`;
  - a dry run returns exactly these shapes. It reports the same `ok` and `code` the real call would, and writes,
    emits and logs nothing.
- **Checks**, in order. The first failure wins. A time exactly at an edge passes:

| `code` | Refused when |
|---|---|
| `invalid_args` | `date` or `time` is malformed, or a field is unknown |
| `bad_date` | `date` is not today or tomorrow (house local) |
| `alarm_off` | `alarm_enabled` is off |
| `day_off` | that weekday's `alarm_<day>` is off |
| `already_ran` | that date's alarm has already run |
| `too_early` | `time` is before 03:00 |
| `too_soon` | `time` is less than 15 min from now |
| `not_before_wake` | `time` is later than that date's effective wake − 15 min. `wake_set` only ever moves a wake **earlier**; moving it later stays `wake_delay` |
| `override_other_date` | a one-time override is set for another date whose alarm hasn't run. The override holds one date, and a launch alarm never drops someone's other one-time wake |
| `busy` | another wake action is running (serialised per house, as above) |

- **Success** writes that date's one-time override once. It then logs one logbook line in the shared time format:
  "Flight Day: launch alarm set for 5:55 AM Tue (Kitchen panel)".
- **Callers and limits** are the same as `wake_delay`. `capabilities.wake` (§5.1) lists `launch_set` only for callers
  allowed to use it.
- **Existing installations** with `legacy_v2` on dispatch it to the configured launch-wake script, which implements this
  same contract and response (§11).

`flightday/control` (screens only, §1.4):
- **Request:** `{domain, service, target: {entity_id}, data}`.
- **Result:** `{}`, or `policy_denied`.

---

## 6. The model (`flightday/model`)

```json
{
  "contract": 3, "contract_minor": 0, "revision": 42,
  "config": { "...": "the full ROLES v1 document (API form)" },
  "home": { "name": "Demo house", "latitude": 28.52, "longitude": -80.68, "elevation": 3,
            "time_zone": "America/New_York", "country": "US", "units": "imperial", "language": "en" },
  "people": { "sam": { "name": "Sam", "picture": "/api/image/serve/…", "user_id": "…", "phone_ready": true } },
  "rooms": { "bedroom": { "name": "Bedroom", "kind": "bedroom" } },
  "screens": { "scr_7k3q": { "online": true, "last_seen": "2026-11-16T06:58:00-05:00", "app_version": "1.0.0", "client_level": 2,
                             "state": "night", "contract": 3 } },
  "entities": { "wake_mon": "time.flightday_wake_mon", "launch_state": "sensor.flightday_launch_state",
                "screen_scr_7k3q_night": "select.flightday_screen_scr_7k3q_night" },
  "lists": { "lights": ["light.bedroom_lamp", "switch.porch_string_lights"], "scenes": ["scene.movie_night"],
             "speakers": ["media_player.bedroom_speaker"], "tvs": ["media_player.living_room_tv"] },
  "hub": { "url": "http://192.0.2.10:8787", "status": "ok", "features": ["space", "nowcast", "backgrounds"], "token": "…" },
  "launch": { "...": "§6.3" },
  "issues": [{ "key": "role_entity_missing", "role": "thermostat", "entity_id": "climate.hallway", "severity": "warning" }],
  "capabilities": { "pairing": true, "static_web": true, "ai": false, "legacy_v2": false },
  "setup_complete": true,
  "integrations": [{ "id": "launch_alarm", "name": "Launch alarm", "kind": "builtin", "provider": "flightday", "enabled": true,
                    "status": "on", "summary": "Weekdays 6:45 AM · Bedroom speaker", "reason": null, "uses": ["sleep_speaker"], "docs": "…" }],
  "lines": [{ "source": "x_bin_day", "key": "recycling", "text": "Recycling goes out tonight", "show": ["briefing", "home"],
             "priority": "normal", "until": "2026-11-17T09:00:00-05:00", "icon": "recycle", "person": null, "posted_at": "…" }],
  "checks": [{ "source": "house_check", "key": "porch_lights_late", "status": "attention", "title": "Porch string lights are on",
              "detail": "On since 6:10 PM", "since": "…", "morning": false, "action": { "label": "Turn off", "domain": "switch",
              "service": "turn_off", "target": { "entity_id": "switch.porch_string_lights" } } }]
}
```

- **`config` is the single source of truth.** The rest is derived and read-only.
- **`lists`** are what the integration lists in Lights, Scenes and Speakers: all eligible entities by domain, minus `hidden`.
  Screens show these instead of filtering registries themselves.
  - **`lists.lights` switch rule.** A `switch.*` is a "light" only if:
    - its name matches the **word-bounded** `lamp|lights?|string|led`
      (the shared helper from FE-H8 M1);
    - **and** none of its friendly name, registry name, original name or object id contains an excluded token.
      Normalize with NFKC, split camelCase, then casefold and tokenize on `[\W_\d]+`. Exclude tokens starting with
      `heat|poolheat|boil|therm|hvac|cool|siren|lock|door|garage|gate|camera|valve|water|pump|sprinkl|irrigat|leak|smoke|gas|alarm|armed|arming|secur|guard`;
      `ac`, `away`, `arm` and `arms` match whole tokens only. `poolheat` also covers the compound "Poolheater".
      Stems match token starts only; bare-stem substrings would drop real lights ("Outdoor light", "Clock light", "Theatre lamp").
      Inside lowercase compounds only whole load words match: `heater|heating|heatpump|boiler|thermostat|cooler|cooling|sprinkler|aircon|conditioner|radiator|furnace|hottub|waterpump|poolpump` ("Spaheater"). Also exclude tokens starting with
      `radiat|furnac|aircon|condition|warmer|immersion|sauna|tub|underfloor|blanket`;
      adjacent `a` and `c` tokens count as `ac` (A/C).
      Bare plug/outlet/socket names and outlet device class no longer qualify;
      "Christmas tree plug" requires the label.
      Only the inclusion expression above is word-bounded; exclusion otherwise fails closed. "Armchair lamp" is allowed; an admin can list any other false exclusion with the `flightday_light` label;
    - **and** it has no `entity_category`.
  - A switch excluded by that rule can only be listed through the HA label `flightday_light`, and only by an admin.
  - **This list is a safety boundary, not a convenience.** `flightday/control` toggles only switches in it (§1.4).
- **`entity_info`** (derived, additive in 3.0; it **replaces** the short-lived `scene_info`, which isn't shipped separately):
  `{<entity_id>: {name, domain, area_id, platform, controllable, reason, scene?}}`.
  - `name`: the friendly name.
  - `area_id`: the entity's area, else its device's area, else null.
  - `platform`: the integration domain, the adapter key, for example `sonos`, `braviatv`, `androidtv_remote`, `roborock`
    or `apple_tv`.
  - `controllable` and `reason`: whether this caller may control it through Flight Day. **`reason` is exactly the
    `policy_denied` reason a `flightday/control` call would return right now** (§1.4, §10). There's one vocabulary, and the
    execution path is the authority. `display_only` is the one hint-only value.
  - `scene: {opaque}`: only on scenes. `opaque` means the stored states can't be read (§1.4).

  **Which entities appear:**
  - every entity in `lists.*`;
  - every entity referenced by `config.roles`, including sensors, weather, calendars, cameras, the vacuum and its map, the
    doorbell, the security panel and the thermostat;
  - each screen's `tv`, plus that TV's `remote` and `streamer`.

  **Projected per caller (need to know):**
  - **People and admins** get every entry, with `controllable: true` and `reason: null` for anything their HA permissions
    allow. Flight Day doesn't second-guess HA permissions for people.
  - **A screen** gets:
    - entries for entities **in its `control` scope**, with `controllable` true or false under §1.4. The reasons are
      `scene_opaque`, `group_member_out_of_scope`, `domain` and `hidden`;
    - entries for **role entities its features display**, with `controllable: false` and `reason: "display_only"`
      unless they're also in scope. The map below is normative (matching `flightday-ha` `d6e6e0a`). An entry appears only
      when the role's **integration (module) is on**:

      | Role entities | Which screens get a display entry |
      |---|---|
      | `weather`, `weather_feels_like`, `agenda_calendars`, `wake_rule_calendars`, `due` | every screen (core) |
      | `thermostat`, `thermostat_sensor`, `indoor_temperature` | every screen, when a comfort integration or Room readings is on |
      | `cameras`, `doorbell` | every screen, when Cameras is on |
      | `security` | every screen |
      | `vacuum`, `vacuum_map` | every screen, when Robot vacuum is on |
      | `sleep_speaker`, `alarm_speaker` | **bedroom-area screens only** |
      | `wake_lights`, `ring_lights`, `goodnight_off` | **none.** Action targets never widen display scope |
      | `tvs[]` | by control scope and the screen's own `tv` binding only |

    - **nothing else.** For screens, **`lists.*` follows the same rule.** A `control: room` screen lists only its own
      room's lights and speakers, plus role entities. A `control: none` screen gets empty control lists.
  - **Updates:** recomputed on entity, device or area registry changes, role or config changes, and screen policy changes.
    Pushed as a model update through `flightday/subscribe`.
  - **The goal: clients never read the HA registries.** Both clients drop `config/entity_registry/list`, `config/device_registry/list` and `config/area_registry/list`. A paired
    screen's websocket use is then exactly: `auth`, `flightday/*`, `get_states`, `subscribe_entities` and
    `subscribe_events: state_changed`. The FE-H8 audit should treat any other command from a screen user as a finding.
  - **Server enforcement (§1.4) is unchanged.** `entity_info` is a hint for the UI, never the authority. Clients show
    `controllable: false` tiles greyed out ("Run this scene from Home Assistant" for scenes; "View only on this screen"
    otherwise).
- **`hub`** is null when no hub is configured.
- **`tvs_status`** (derived, additive): `{<media_player>: {picture_off: {configured, owned}}}` for TVs with the Bravia
  extra (§9.10). It never carries the PSK.
- **`integrations`, `lines`, `checks`:** INTEGRATIONS.md §3–4. `integrations` lists every built-in plus each registered
  `x_*` integration, with its status.
  - Lines and checks from disabled integrations are left out.
  - A line with a `person` is projected only to that person's devices, and into briefings whose crew includes them.

### 6.1 Projections

| Field | admin | user | screen |
|---|---|---|---|
| `hub.token` | ✓ | — | — |
| `config.people[].notify`, `config.people[].legacy_key` | ✓ | ✓ | — |
| `people[].user_id` | ✓ | ✓ | — |
| `issues` | full | full | `key` and `severity` only |
| everything else | ✓ | ✓ | ✓ |

Screens never receive credentials of any kind. Hub reads need no token, and screens save their settings through
`screen/prefs`.

### 6.2 Time

All timestamps are ISO 8601 with the home's offset. Clients format them with the shared or per-screen `time_format`;
the integration never sends preformatted clock text, except the English `summary` strings in ROLES §6.4.

### 6.3 The launch object

This is the same object as the `launch_state` attributes.

```json
{ "state": "snoozed", "alarm_id": "2026-11-16T07:00", "seq": 9, "test": false,
  "launch_at": "2026-11-16T07:12:00-05:00", "count_at": "2026-11-16T07:11:00-05:00",
  "deadline": "2026-11-16T07:30:00-05:00",
  "deadline_reason": { "kind": "event", "title": "Team sync", "at": "2026-11-16T08:15:00-05:00", "lead_min": 45 },
  "crew": ["sam", "riley"], "quiet": false, "bedroom": "full", "snoozes": 1, "can_snooze": true,
  "screens": ["scr_7k3q", "scr_p4n1"], "up_at": null, "sleep_scope": "house", "back_to_bed": false,
  "next_wake": { "at": "2026-11-17T06:45:00-05:00", "date": "2026-11-17", "source": "weekly", "armed": true,
                 "skipped_today": false, "delay": { "earliest": "2026-11-17T06:56:00-05:00", "latest": "2026-11-17T18:45:00-05:00", "up_by": null } } }
```

---

## 7. Pairing over HTTP (no keyboard, no cloud)

### 7.1 Start: `POST /api/flightday/pair/start`. No auth; LAN only

- **Request:** `{secret, name_hint, kind, platform, app_version, legacy_id?}`. `legacy_id` (optional, `^[a-z0-9-]{1,40}$`) is
  sent only by the legacy house's screens during the switch-over self-pair (§7.3b, G16), and is stored on the pending code. `secret` is 32 random bytes, base64url, generated by
  the screen and kept in memory only.
- **200:** `{code: "7K3Q-M2", expires_at, poll_interval_s: 3, approve_path: "/flightday/pair?code=7K3QM2"}`.
- **Code:** 6 characters from `23456789ABCDEFGHJKMNPQRSTVWXYZ`, shown as `XXXX-XX`. It expires after 10 minutes, works
  once.
- **Pending limit:** at most 3 codes can be pending at a time, house-wide. A fourth start gets **`429 too_many_pending`** with
  `Retry-After` set to the seconds until the oldest pending code expires. The screen says "Other screens are pairing · trying
  again in {s} s" and retries by itself.
- **Errors:**
  - `403 not_local`: the remote address isn't loopback, RFC 1918, link-local or ULA, after HA's trusted-proxy handling
  - `429 rate_limited`: more than 5 starts per minute from one IP, or more than 30 per minute house-wide
  - `503 pairing_disabled`: the integration option is off, or the HA version is outside the FE-H8 range
- **Side effects:**
  - an HA persistent notification: "**<name_hint> wants to join Flight Day** · Approve", linking to `approve_path`
  - a push to every admin person who has a `notify` target, opening the same link

### 7.2 Poll: `GET /api/flightday/pair/poll?code=7K3QM2`, with header `X-Flightday-Pair-Secret: <secret>`

| Response | Body |
|---|---|
| 200 pending | `{status: "pending"}` |
| 200 approved | `{status: "approved", screen: {…ROLES screen…}, access_token, token_type: "long_lived"}`. **Returned exactly once** |
| 200 denied | `{status: "denied"}` |
| 404 | `code_unknown` (wrong code, wrong secret, or expired) |
| 410 | `code_used` |
| 429 | Polling faster than once per second **for this code and secret**. The limit is per code, not per IP, so several screens behind one address (NAT or guest Wi-Fi) don't throttle each other. A bad secret counts against the code and doesn't reveal whether it exists |

### 7.3 Approve (admin)

1. `/flightday/pair?code=` is a page of the web app the integration serves (§8). The admin signs in there with HA OAuth on
   the same host.
2. The page calls `flightday/pair/list`, then `flightday/pair/approve {code, name, area, kind?, control?, legacy_id?}` or
   `flightday/pair/deny {code}`.
   - **`legacy_id`** defaults to the pending code's. A different value gives `invalid_args`.
   - **Rebind:** if a configured screen already carries that `legacy_id` (from the legacy import, ROLES §8), approval
     **binds to that existing `screen_id`**. It keeps the screen's settings and prefs and never creates a duplicate.
     Otherwise it creates a new screen.
   - **Admin only.** A screen token can never approve or bind (`unauthorized`).
3. Approval creates the screen (ROLES §3.3 defaults), **its own HA user**, its device and its token (§1.2). A failure at any step
   rolls back the others, so a screen never exists without its user, or the reverse.

### 7.3b Setup on a paired screen, and switching a signed-in panel to a screen account

- **Paired screen tokens are never promoted.** First-house setup (onboarding S4 guidance, S6 and S7) needs an **admin session**:
  - the Flight Day app signed in as an admin;
  - the web onboarding at `/flightday/` in an admin's browser;
  - or the HA config flow.
- **The approve page offers setup.** When `setup_complete` is false, the approve page continues after Approve with "This
  house isn't set up yet · Set it up now (about 2 minutes)". It runs S6 and S7 in the admin's browser, then returns to the
  waiting screen.
- **Switching a signed-in panel or tablet to a screen account.** An admin who signed in on a panel or tablet to do setup can
  switch it, and the app recommends it:
  1. The app calls `pair/start` itself.
  2. It approves its own code with the same admin connection (`pair/approve`).
  3. It polls for the screen token.
  4. It calls `auth/delete_refresh_token` on its own admin refresh token.

  From then on the panel is a paired, read-only screen. Self-approval like this is allowed only on the admin's own
  connection. The logbook records it as **"{screen} self-approved"**, or **"{screen} self-approved (legacy {legacy_id})"**
  when it rebinds an imported legacy screen.
- **Switch-over order** (legacy house, G16 then G10):
  1. each house screen self-pairs with its `legacy_id` (§7.3b), rebinding to its imported screen;
  2. then it imports its own hub prefs with `screen/prefs/set {if_absent: true}` (§5.2).

### 7.4 Advanced fallbacks (shown under "Other ways to connect")

- Sign in on this device with HA OAuth (WebView on a TV, D-pad keyboard).
- Paste a long-lived token. The UI warns: "This token has the permissions of the person who made it."

---

## 8. Static paths

| Path | What | Auth |
|---|---|---|
| `/flightday/` | The web app (FE-H9), pinned to the integration release. Includes `/flightday/pair` | Files are public; the app signs in with HA OAuth on the same host |
| `/flightday_static/sounds/manifest.json` | `[{id: "thunderstorm", file, duration_s, loop: true, credit}]` | Public |
| `/flightday_static/sounds/<id>.mp3` | Sleep sounds and the alarm bed (`morning-bed`, `liftoff`), so a speaker can play them. Replaces copying files to `/local/sleep/` | Public |
| Sidebar panel "Flight Day" | Optional (an admin option); an iframe of `/flightday/` | HA session |

---

## 9. Behaviour

These rules are generalised from v2. Times are local. Every light write follows the warm rule (§1.4).

**Night** means `sleep_mode` is on **or** daily local [21:00, end).
End is the next wake if it falls before 12:00 on that morning, otherwise 10:00.
Missing/invalid alarms and weekends therefore use 10:00. Bedroom-screen `identify` and bedroom-TV `test_picture` use this
same boundary. Sleep mode also refuses TV tests outside the bedroom. The alarm's dawn is the visible-night exception.

### 9.1 Start (T−10) and the deadline

**Trigger.** At the day's wake time minus 10 min, or `wake_override` minus 10 min on its date. A launch starts only when
all of these hold:
- `alarm_enabled` is on;
- `alarm_<day>` is on, or an override is set for that date;
- `launch_state` is `idle`, `up` or `scrubbed`.

Recovery (§9.7) covers the case where HA was down at that moment.

**Crew.**
- The value comes from `crew_<day>`: `everyone`, meaning every person with `wakes: true`, or a single person id.
- **A single person is a quiet launch** only when that person has a `wakes_person` screen that is online and can show
  notifications. Otherwise it **falls back to everyone**. Goodnight then said "Quiet launch · needs <name>'s phone · full
  launch instead".

**Deadline** (as v2 §7, generalised). The deadline is the earliest of these candidates:
- `up_by_<day>`, unless it's 00:00 (reason `{kind: "up_by", day}`);
- the first **timed** event on `wake_rule_calendars` in [launch_at, launch_at + 6 h], minus `ready_lead` (reason
  `{kind: "event", title, at, lead_min}`);
- when `wake_rule_due` is on, the first `due` item due before 12:00 in that window, minus `ready_lead` (reason
  `{kind: "due", title, at, lead_min}`);
- `launch_at` + `snooze_window` (reason `{kind: "window", minutes}`).

Then:
- **Floor:** the deadline is never earlier than `launch_at`.
- **Quiet launches:** events from `private_sources` belonging to people not in the crew are ignored.
- **All-day events** never count.
- **Frozen:** the deadline doesn't change for the rest of the morning.

**Targets.**
- **Full launch:** every screen with `alarm: true`.
- **Quiet launch:** screens with `alarm: true` outside the bedroom area, plus the crew member's `wakes_person` devices.
- **Test:** only the listed screens.

**Actions at start:**
1. Set `alarm_id`, `launch_at`, `count_at = launch_at − 600 s`, the deadline, crew, `quiet` and the screens.
2. Snapshot the on/off state and brightness of `wake_lights` and `ring_lights`.
3. Set `launch_state` to `countdown`.
4. Emit `launch_sequence` with `kind: first`, `duration_s: 600`, `scene_from: 0`, and `bedroom` set to `full` or, on a
   quiet launch, `silent`.
5. Start the light ramp and the volume ramp. Neither blocks the start.
6. **Full launches only:** for each target screen that is a TV with `bring_to_front`, turn it on and open the app
   (`remote.turn_on` activity `flightday://wall`; on `legacy_v2` houses, `omarchywall://wall`).
7. Set the comfort schedule's Wake temperature (§9.9).

**Light ramp:**
- `wake_lights` go from their current brightness to 100 % at the warmest colour temperature by `launch_at`.
- Curve x^1.6, in steps of 15 s. Platforms that poll the cloud (for example `govee`) use 60 s steps.
- Switches turn on at `launch_at`.
- **On a quiet launch, members in the bedroom area are skipped.**

**Volume ramp** (full launches only, on `alarm_speaker`, or `sleep_speaker` when there's no alarm speaker). The
integration owns this ramp; in v2 the bedroom TV app ran it.
- It starts at the live `volume_level × 100` and rises linearly to `alarm_max_volume` over the countdown, in 15 s steps.
- If the volume is already above the maximum, it holds.
- An external volume change (the remote) becomes the new starting point.
- **It never unmutes in the morning.**
- With no live volume, it writes nothing.

**Alarm audio** (who plays it is listed in the event's `audio_screens`, §4.1):
- **`screens`** (the default without a speaker; ROLES §5): **every target screen plays the morning bed and the liftoff
  rumble itself**, at the device's own volume. A screen app may ease its own playback volume up across the countdown.
  Phones and watches use their system alarm path (AlarmKit, or a time-sensitive notification). `audio_screens` = the
  targets.
- `sleep_sound_on: screen:<id>`: that screen plays the morning bed and the liftoff rumble itself, at 100 % app level
  (v2 behaviour; the rumble pre-roll is 8.5 s). `audio_screens` = `[id]`.
- `speaker`: the integration plays `morning-bed` on the speaker at the start and `liftoff` at `launch_at` − 8.5 s. This
  is best effort; network speakers can drift about ±2 s, and that is stated in the docs. `audio_screens` = `[]`.
- **Quiet launches:** bedroom-area screens are not in `audio_screens`; the crew member's phone is.

**Visual dawn without lights.** With no `wake_lights`, nothing in the house changes. Every target screen shows the dawn
scene, and raises its own brightness across the countdown where the platform allows it: the Android panel backlight or
brightness; iPhone or iPad `UIScreen.brightness` while in the foreground, restored afterwards. Mac and TVs show the scene
only. With lights, screens do the same and the lights ramp too.

### 9.2 Countdown, liftoff and advance

- **Liftoff** at `launch_at`, in `countdown`:
  1. state `ringing`;
  2. `ring_lights` on (full launches);
  3. bedroom TVs with `bravia_picture_off`: picture on;
  4. emit `wake`.
- **Auto-stop:** after 15 min in `ringing`, the integration runs `up` with `by: timeout`.
- **`advance`** (countdown only):
  - `minutes` shortens the count to no less than T−1:00.
  - `now` sets T−10 s.
  - Then: update `launch_at` and `count_at`, re-aim the light ramp at the new time, and emit `launch_sequence` with
    `advanced: true`.
  - `alarm_id` and the deadline stay the same, and the morning bed doesn't restart.

### 9.3 Snooze and relaunch (as v2)

**Snooze** is allowed in `countdown` and `ringing`.
1. Next liftoff = min(now + `snooze_minutes` + 1 min, deadline).
2. If that is less than 3 min away, or `snooze_window` is 0: emit `snooze_denied` and return `denied`.
3. Otherwise:
   - set `launch_at`, and `count_at = launch_at − 60 s`; `snoozes` += 1;
   - state `snoozed`;
   - hold the light ramp at its current level; `ring_lights` off;
   - set the speaker back to `sleep_volume`;
   - emit `snooze` with `until = count_at` and `final = (launch_at == deadline)`.

**Relaunch** at `count_at`, in `snoozed`:
- state `countdown`;
- emit `launch_sequence` with `kind` `relaunch` (or `final` when this liftoff is the deadline), `duration_s: 60`,
  `scene_from: 0.8`, and `bedroom: gentle` (`full` when final; `silent` on quiet launches);
- the lights go from their held level to 100 % over 60 s.

### 9.4 I'm up and Scrub (as v2)

**`up`:**
1. State `up`; set `up_at`; stop the ramps.
2. `wake_lights` go to 100 % warmest over 30 s; `ring_lights` on (full launches).
3. `sleep_mode` off; `sleep_scope: house`.
4. Restore `day_volume`, **volume only**.
5. Emit `up`, then write `last_morning` and the morning log.
6. Clear `wake_override` if it was for today.

**`scrub`:**
1. State `scrubbed`; stop the ramps.
2. Restore the snapshotted on/off state and brightness of `wake_lights`, at the warmest colour (no colour replay).
3. `ring_lights` off; speaker back to `sleep_volume`.
4. Emit `scrub`, then write the log.
5. **`sleep_mode` stays on.**

**Reset:**
- At 12:00, `up` and `scrubbed` return to `idle`.
- Goodnight also resets to `idle`.

### 9.5 Back to bed (as v2)

Allowed in `up` before 12:00. It:
- sets `sleep_scope: bedroom` and turns `sleep_mode` on, for the bedroom only;
- plays the sleep sound at `sleep_volume`;
- turns `ring_lights` off;
- sets Picture off on bedroom TVs that have `bravia_picture_off`;
- emits `back_to_bed` with `screens` = the bedroom-area screens.

It sets no new alarm. Screens outside the bedroom stay in day mode, and clients honour `sleep_scope` when they reconnect.

### 9.6 Goodnight (as v2 §8.5 plus `ha/scripts/goodnight.yaml`)

1. Save `day_volume` from the live `sleep_speaker` volume.
2. If `sleep_sound` isn't `Off`: unmute `sleep_speaker` **before** setting the volume, then set it to `sleep_volume`.
3. **Start the sound:**
   - `speaker`: `play_media` of `/flightday_static/sounds/<id>.mp3`, with `repeat_set: one` where the player supports it.
     Otherwise the integration replays the file when it ends.
   - `screen:<id>`: the event carries `sound_url`, and the screen plays it.
   - **`screens`** (no speaker): the event carries `sound_url` and `audio_screens`, meaning the alarm screens in the
     bedroom area or, if there are none, the screen that pressed Goodnight (`by`). Those screens play the sound
     themselves, at their device volume. With no screen able to play it (a phone with Flight Day in the background), the
     sound is skipped and Goodnight says "Sleep sound plays on this device when Flight Day is open".
   - **Timer:** with `sleep_timer` > 0, the volume fades over the last 20 min and the sound stops when the timer ends.
4. **Turn off what `goodnight_off` lists.** Never touched: `sleep_speaker`, `alarm_speaker`, the TV of a screen named by
   `sleep_sound_on`, `except` and `hidden`.
5. **Bedroom-area screens that are TVs with `bring_to_front`:** bring the app to the front, then after 6 s apply
   Picture off when the TV has `bravia_picture_off`.
6. `sleep_mode` on; `sleep_scope` from the request; `launch_state` back to `idle`; `snoozes` to 0; `back_to_bed` cleared.
7. Comfort schedule: the Night temperature (§9.9).
8. Emit `goodnight`. `tomorrow.deadline_preview` uses the §9.1 rule on calendar data available now; the deadline computed
   at T−10 is authoritative.

**Sleep volume follows the speaker.** While `sleep_mode` is on, a change to the speaker's volume (for example from the
remote) is mirrored into `sleep_volume`, with a feedback guard (as v2). Morning ramp writes never overwrite it.

**Bedtime targets never trigger anything.**

### 9.7 Recovery after an HA restart

- `countdown` and now ≥ `launch_at`: ring.
- `snoozed` and now ≥ `count_at`: relaunch.
- `countdown` before `launch_at`: resume the light and volume ramps toward `launch_at`.
- A missed T−10 (HA was down) with now < `launch_at`: start the launch with the remaining time as `duration_s`.

Screens keep their own safety net: they start the scene at T−10 if no `launch_sequence` arrives, and lift off at T−0
(existing behaviour).

### 9.8 Test alarm

- **Guards:** `launch_state` is `idle`, `sleep_mode` is off, and **no listed screen is in the bedroom area**
  (`test_in_bedroom`).
- **What runs:** the same state machine with `test: true`.
- **What doesn't:** no lights, speakers or TV commands; no comfort; no writes to `sleep_mode` or `last_morning`.
- Only the listed screens react.

### 9.9 Comfort schedule (v3.0; Smart Comfort is 3.1)

These apply when `comfort_schedule` is on and a `thermostat` role is set.

**When it writes:**
- **Night:** at Goodnight, `temp_night`.
- **Wake:** when a real launch starts, `temp_wake`. On a day whose alarm is off, it writes at that day's wake time
  instead.
- **Day:** at `day_starts`, `temp_day`. This needs `launch_state: up` (or the wake time to have passed on a day without
  an alarm), and `day_starts` later than the wake time.

**Rules:**
- **Mode-preserving:** it writes only the setpoint for the current `hvac_mode` (`heat` or `cool`).
- **Off is sacred:** in `off` it does nothing (`skipped_off`).
- **Other modes:** in `heat_cool` / `auto` it does nothing (`skipped_mode`, with a Repairs note "Comfort schedule needs
  Heat or Cool").
- **Unavailable:** it does nothing (`skipped_unavailable`).
- **Manual changes:** after a manual setpoint change it holds for 15 min (`held`).
- **No repeats:** it never writes the same value twice within 15 min.

---

### 9.10 Adapter: Sony Bravia Picture off

Picture off keeps a Sony TV fully awake, with the app running and night audio playing, while the panel shows nothing. The
TV stays black. It's cosmetic: **an adapter failure never affects the alarm or Goodnight.**

**When it's available, for one `tvs[]` entry. All four must hold:**
1. a person confirmed `extras: bravia_picture_off` (the suggestion engine offers it for `braviatv` TVs, ROLES §6.3);
2. a host: taken from that TV device's `braviatv` config entry (`entry.data.host`, not secret), or entered by an admin;
3. a **pre-shared key stored by Flight Day** for that TV;
4. `getPowerSavingMode` answers (no auth needed).

If any of these fails, status is `unavailable`, with Repairs "Add the TV's pre-shared key to use Picture off" or "Can't
reach {tv}". Nothing else changes.

**PSK storage:**
- Flight Day doesn't read the `braviatv` entry's credentials or `secrets.yaml`.
- The admin enters the PSK once. Either the options flow ("Sony Bravia Picture off") or `flightday/tv/set_psk
  {media_player, psk}` (admin; write-only: it's never returned or projected, not even to admins) stores it in a separate
  `.storage/flightday_secrets`.
- The model shows only `tvs_status[media_player].picture_off: {configured, owned}`.
- **Diagnostics redact it.** The FE-H14 importer asks the owner to enter it. It is not copied from YAML.

**House command adapter (optional, `tvs[].picture_commands`; legacy house, G8).** When a `tvs[]` entry carries
`picture_commands: {on: rest_command.…, off: rest_command.…}`, Picture on and off call those HA `rest_command` entities at the
same call points. They replace the PSK REST calls and the host lookup. The **ownership and fail-closed rules still apply**.
The current mode is still read with `getPowerSavingMode` when the host is known. If it can't be read, "on" runs only after a
Flight Day "off" and never otherwise. An existing installation can retain its configured picture commands this way,
with no PSK copied into Flight Day.


**Calls.** `POST http://{host}/sony/system`, header `X-Auth-PSK`, body
`{"method":"setPowerSavingMode","id":52,"params":[{"mode":…}],"version":"1.0"}`. Modes are `off` (normal), `low`, `high`
and `pictureOff`. Timeout 3 s. Read the mode with `getPowerSavingMode`, and check `getPowerStatus` first: a TV in standby
is never touched.

**Ownership** (as in v2, where the app only ever undid its own Picture off):

| Operation | Rule |
|---|---|
| **Picture off** | Read the current mode. If it isn't `pictureOff`: store `prior_mode` and `owned: true` (persisted per TV), then set `pictureOff`. If it's already `pictureOff` (someone else set it): don't take ownership, and change nothing |
| **Picture on** | Only when `owned` is true **and** the current mode is `pictureOff`: set `prior_mode` (default `off`), then clear `owned`. Otherwise do nothing. Flight Day never changes a power-saving mode it didn't set |
| **Fail-closed** | Any error (no PSK, 403, timeout, unreachable, unknown mode) changes nothing, logs once, and raises one Repairs issue per TV per day. There's no retry loop, except one retry after 2 s for the liftoff Picture on, because the dawn must be visible |

**When it's called.** Only for `tvs[]` entries that have this extra and a screen in the **bedroom area**. **Test alarms
and quiet launches never call it.**

| Moment | Action |
|---|---|
| Full launch start (T−10, §9.1), after bring-to-front | Picture on, so the dawn scene is visible |
| Snooze (§9.3) | Picture off |
| Relaunch and liftoff (§9.2, §9.3) | Picture on (idempotent) |
| I'm up | Leave as is (on) |
| Scrub | Picture off |
| Goodnight (§9.6 step 5) | Picture off, 6 s after bring-to-front |
| Back to bed (§9.5) | Picture off |
| **At night, from the TV's own screen:** night controls shown or hidden, and re-assert | The screen asks through `flightday/control` (§1.4, domain `flightday`, service `tv_picture`, `{on}`, own TV only). A Sony in Picture off turns the picture back on at the next remote key without telling the app, so while idle at night the screen sends `tv_picture {on: false}` at most every 20 s, as v2 did. The integration skips the write when the mode is already `pictureOff`. During that TV's full launch `countdown` or `ringing`, Picture-off requests are refused with WS error `launch_active`, preserving the dawn. The guard reads the live engine, including relaunch before snapshot publication |

Superseded or obsolete hooks silently skip: they never mark the adapter unavailable or raise Repairs. Accepted
requests that change no mode do not advance the TV generation.

**TV test guard** (for `tv/test_picture`, and for builders' read probes). The checks run in order, and the first one that
fails refuses the call:

| # | Check | Refusal |
|---|---|---|
| 1 | The TV's `media_player` state is `off`, `standby` or `unavailable`, or `getPowerStatus` isn't `active` | `tv_off` |
| 2 | `sleep_mode` is on, or the TV is a **bedroom-area screen's TV** (`screens[].tv` with that screen's `area` = `bedroom`) during **Night** as defined in §9 | `quiet_hours` |
| 3 | **The TV is in use.** Any one of these counts:<br>(a) the TV's `media_player` is `playing`, `paused` or `buffering`;<br>(b) it has a non-empty `media_title`;<br>(c) its `app_id` is something other than a **home app** (an unknown or missing `app_id` included, and `com.sony.dtv.tvx` explicitly);<br>(d) the TV's `tvs[].streamer` is `playing`, `paused` or `buffering`;<br>(e) a screen bound to this TV (`screens[].tv`) sent a heartbeat within **180 s** with `foreground: true`, `state` of `day` or `alarm`, and `last_input_s` < **300** | `tv_in_use` |
| 4 | A bound screen's heartbeat is **older than 180 s or missing**, while the TV is on | `tv_in_use` (fail-closed: unknown counts as in use) |

**Home apps** (the TV is idle when one of these is in front): Flight Day (`app.flightday`), Google TV
Home (`com.google.android.apps.tv.launcherx`, which Sony Google TV models use as their home), Android TV Home
(`com.google.android.tvlauncher`, which older Android TV models use) and Projectivy (`com.spocky.projengmenu`). The
integration keeps this list as data. **Ids only:** it matches exactly on `app_id`, and there is no `app_name` matching. An
unknown or missing `app_id` while the TV is on counts as in use (fail-closed).

**Where `app_id` comes from:**
1. the TV's `media_player` (`tvs[].media_player`);
2. otherwise, the `androidtv_remote` media_player on the same device as the TV's `tvs[].remote`. The `braviatv` entity may not
   report it.

If neither has it, the TV counts as in use.

**House-flavor app id.** The public source lists only `app.flightday`. On the legacy house, the FE-H14 importer adds the house
flavor's application id to `extra_home_app_ids` in `.storage/flightday`, under the `legacy_v2` option. It's data, never source,
so no personal name ships in the integration's code.

**Explicitly in use: `com.sony.dtv.tvx`.** That's Sony's TV and input app, and the Sony reports it while showing an HDMI input
such as the Apple TV, or a tuner. Any input or tuner app counts the same way. After merging `extra_home_app_ids`, remove the Sony packages in the
web launcher catalog: `com.sony.dtv.tvx`, `com.sony.dtv.promos`, `com.sony.dtv.smarthelp`,
`com.sony.dtv.notificationcenter`, `com.sony.dtv.seeds.iot`, `com.sony.dtv.sonyselect`, `com.sony.dtv.livingfit`
and `com.sony.dtv.ecodashboard`. Extras cannot override this denylist. The list grows only with verified ids.

**Idle** therefore means: on, not playing, a home app in front, and either nobody has touched the bound screen for 5 minutes or
it's in Ambient.

### 9.11 Delay and cancel the wake (`wake_delay`, `wake_cancel`)

These follow the v2 house contract (`ha/wake-v2/wake-delay.md`), mapped onto the engine.

**Which wake.**
- **A running wake** (`countdown`, `ringing` or `snoozed`): its current `launch_at`.
- **Otherwise:** today's still-upcoming effective wake, including its T−10 window; else tomorrow's. An explicit ISO `at`
  selects its own date.
- **"Effective"** means the weekly `wake_<day>`, or that date's `wake_override`.
- **Armed:** the wake must be armed (`alarm_enabled`, plus `alarm_<day>` or an override for that date), else `no_wake`.
  Dates after tomorrow have no wake for these actions.

**`wake_delay` checks, in order:**
1. **Inputs:** exactly one of `minutes` or `at`, else `invalid_args`.
2. **Later:** the new time must be later than the effective wake, else `invalid_args`.
3. **Same date:** the new time stays on the wake date; there's no rollover.
4. **Too soon:** the new time is at least **11 minutes from now** (room for a fresh T−10 countdown), else `too_soon`.
5. **Too far:** the new time is at most **12 hours from now**, else `too_far`.
6. **Up-by:** when that day's `up_by_<day>` is set, a new time after it needs `force`, else `after_up_by`.

`force` bypasses only check 6. It never bypasses the time limits or arming.

**`wake_delay` on an inactive wake** (`idle`, `up`, `scrubbed`):
- set `wake_override` to the new time (just once);
- emit `wake_delayed`;
- nothing else.

The comfort schedule's Wake temperature follows automatically, because it fires at the new launch's T−10 (§9.9).

**`wake_delay` on a running wake** (`countdown`, `ringing`, `snoozed`): "back to sleep, then a new wake".
1. Stop the ramps. Restore `wake_lights` from the snapshot at the warmest colour, as Scrub does. Turn `ring_lights` off.
2. `sleep_mode` stays on and `sleep_scope` doesn't change. The speaker goes back to `sleep_volume`, and the sleep sound
   resumes on the `audio_screens` or speaker, as Back to bed does.
3. Bedroom TVs with `bravia_picture_off` get Picture off (§9.10).
4. `launch_state` becomes **`idle`**, not `scrubbed`, because the wake isn't over for today. The alarm's de-dupe id is
   cleared, so the new time can start a fresh launch on the same date.
5. Set `wake_override` to the new time.
6. **Comfort:** sleep mode is still on, so the comfort schedule returns to the **Night** setpoint (§9.9). It's
   mode-preserving and skipped when Off or `held`, so Off is never changed.
7. Emit `wake_delayed`.

There's no full Goodnight, and no house-wide lights-off.

**`wake_cancel` (`scope: today`):**
- **Running wake:** exactly **Scrub** (§9.4: alarm off for today, back to night, sleep stays on), then
  `wake_cancelled`.
- **Upcoming wake today:** record `skipped_today`, a one-shot skip of today's date. The weekly switches don't change.
  `next_liftoff` moves to the next armed day. Emit `wake_cancelled`.
- **No armed wake today:** `no_wake`.

**`ran` and `warnings`** report what actually completed. Values for `ran`: `scrub`, `bedroom_sleep`, `tv_picture_off`,
`comfort_night`, `skip_today`. Values for `warnings`: `comfort_not_applied` (Off, held or unavailable),
`tv_picture_off_failed`. A dry run always returns `ran: []`.

**Reads.** `launch.next_wake` (§6.3) gives screens everything they need without reading any sensor:
- `{at, date, source, armed, skipped_today, delay: {earliest, latest, up_by}}`;
- `source` is `weekly`, `override` or `delayed`;
- `earliest` = now + 11 min, and `latest` = the end of the wake date or now + 12 h, whichever is earlier.

**House rules:**
- Nothing here plays a sound or lights a bedroom screen beyond its own night controls.
- Bedtime stays a target only.
- Thermostat Off is never touched.

## 10. Error codes

Websocket errors use these as `code`. Service validation errors use them as `translation_key`.

| Code | Meaning |
|---|---|
| `unauthorized` | This principal can't perform the operation (§1.3) |
| `not_admin` | An admin-only command |
| `invalid` | Bad input. Includes `pointer` and `message` |
| `unknown_entity`, `unknown_area`, `unknown_screen`, `unknown_person` | A reference doesn't exist (ROLES §4) |
| `unsupported_entity` | The entity can't do what its role needs |
| `duplicate` | An id isn't unique |
| `legacy_disabled` | A `legacy_*` field is set without the `legacy_v2` option |
| `revision_conflict` | `base_revision` is stale. The current model is included |
| `module_requirements` | The module's roles are missing (ROLES §5) |
| `policy_denied` | `flightday/control` refused under the screen's policy |
| `quiet_hours` | A visible or audible action on a bedroom screen during night (identify) |
| `test_in_bedroom` | A test alarm targeted a bedroom-area screen |
| `not_local`, `rate_limited`, `too_many_pending`, `pairing_disabled`, `code_unknown`, `code_used` | Pairing (§7) |
| `policy_denied` reasons: `out_of_scope`, `hidden`, `domain`, `scene_opaque`, `group_member_out_of_scope`, `media_not_browsed`, `no_adapter`, `rate_limited` | §1.4 |
| `unknown_source`, `too_many_lines` | Extension API (INTEGRATIONS §4) |
| `launch_active` | Picture-off refused during this TV's active visible launch |
| `tv_off`, `tv_in_use` | TV test guard (§9.10) |
| `invalid_args`, `no_wake`, `too_soon`, `too_far`, `after_up_by`, `busy` | `wake_delay` / `wake_cancel` (§5.4, §9.11). Returned inside `{ok: false, code, message}`, matching the house-script contract |
| `bad_date`, `alarm_off`, `day_off`, `already_ran`, `too_early`, `not_before_wake`, `override_other_date` (plus `invalid_args`, `too_soon`, `busy`) | `wake_set` (§5.4). Same `{ok: false, code, message}` shape, plus `reason`, a deprecated alias of `code`, for one release |
| `too_many_screens`, `repair_needed` | Screen limit, and screens from the pre-release shared-user design (§1.2) |
| `not_ready` | Called before the config entry loaded. Retryable after the `ready` event |

---

## 11. Legacy v2: the legacy house only (option `legacy_v2`)

**Guarded comfort bridge (FE-H8f).** Exact action contract:

| Action | Strict client data | Classification |
|---|---|---|
| `comfort_resume` | `{}` | Thermostat |
| `comfort_fresh_air_start` | `{}` | Thermostat |
| `comfort_fresh_air_end` | `{}` | Thermostat |
| `comfort_keep_open` | `{minutes?: int 1–240}`; default 60 | Thermostat |
| `comfort_dismiss` | `{kind: "not_today" \| "just_off" \| "keep_off" \| "leave_it"}` | House |
| `comfort_plan_skip` | `{}` | Thermostat |
| `house_check_dismiss` | `{fid: string, days: int 1–30}`; fid 1–64 ASCII characters matching `[A-Za-z0-9_.:-]+` | House |

All rows require an authenticated screen, `control: house`, live legacy mode and scope/registry visibility checks on the fixed backing script. Thermostat rows also require the thermostat role in scope, share climate's per-screen one-write-per-five-seconds throttle and write a logbook entry naming the screen. Integers are strict (booleans, floats and numeric strings are rejected). No extra data keys are allowed, with one compatibility exception: a string `by` is accepted and discarded. The server always supplies `by` from the authenticated screen ID; these production script fields accept text and do not resolve names. Clients should stop sending `by`.

**Off is sacred:** only a person's dedicated `comfort_resume` gesture may resume from Off. All other thermostat rows fail closed while the thermostat is Off. In particular the production fresh-air-end script calls Resume internally, so Close up must not dispatch from Off; the person must use Resume explicitly. No automatic caller may invoke Resume. Script-side schedule/safety checks remain in force. A person's explicit Heat or Cool through the climate row may also end an Off (§1.4, owner decision).

Replan and suggestion dismiss are **not available on the legacy house (no HA script); clients hide them unless advertised**. More precisely, replan is an Omarchy systemd path-unit workflow, with no HA script or `actions.replan`. Production has `script.comfort_plan_dismiss`, but the plan sensor does not advertise `actions.dismiss`; it is therefore not admitted to this allowlist. Neither `comfort_suggest` (fresh-air notices) nor a guessed script name is a substitute. Future advertisement requires a separately reviewed schema before dispatch is admitted.

The legacy shim accepts only `flightday/control {domain: "script", service: "turn_on", target: {entity_id: "script.<action>"}, data: <fields>}` (or `service_data` instead of `data`, never both). Fields are the same flat object as in the table, without an HA `variables` wrapper. It invokes the same validator, lock, Off guard and throttle as `flightday/action`; arbitrary script control remains refused. Only the server wraps validated fields and its authenticated `by` in HA `script.turn_on` variables.
The legacy soundbar helper retains its fixed house-only scoped bridge.

**Event mirror.** With `legacy_v2` on, each v3 event is also fired under the **legacy v2 event type** (the pre-rename
product slug, recorded in the private legacy-house notes), with the v2 payload:
- `v: 2`.
- `crew`: `everyone` becomes `both`, and a person id becomes its `legacy_key`.
- `screens` and `by` become `legacy_id` values. Screens without one are dropped; other sources keep `ha`, `timeout` or
  `input`.
- `deadline_reason`: the v2 string, for example "Team sync 09:00 − 45 min", "up by (Saturday setting)" or "30 min after
  wake".
- `wake_now`, `ping` and `ready` aren't mirrored.

**Importer (FE-H14).** It reads every helper in the §2.1 "v2 equivalent" column, writes the values into v3 entities, and
imports the role map (ROLES §8).
- The v2 automations and scripts are **disabled, not deleted**, with snapshots.
- `input_boolean.launch_phone_*` becomes `wakes_person` on the matching Apple screens when they register.

**Credential migration** (automatic; the maintainer's rule: one credential per screen, no step for him). **Sealed
until final:**
- **Before `live`** (`installed`, `shadow`, `engine_live`, or any unrecognised value): the client is in Legacy mode and uses
  its old house credential exactly as it does today.
- **At `live`:** the old credential is used **only** for §7.3b self-approval (`pair/start`, `pair/approve`, `pair/poll`) and
  its crash-recovery re-runs (below).
  - Once the screen token is stored, the old credential is **sealed**: kept in the OS keystore and not loaded into any
    connection.
  - No regression: it's the credential the screens hold today.
- **Rollback before `final`** (`switch_state` moves from `live` back to an earlier state): the client unseals the old
  credential and reopens Legacy mode.
- **At `final`: clients delete locally; only the server revokes.** `auth/delete_refresh_token` revokes the token itself,
  for every holder. On the legacy house, every house client holds **one shared long-lived token**: pasted into Android's
  config, and kept in an iCloud-synced Keychain item on Apple. The maintainer's host tooling uses long-lived tokens too.
  - **Client:** it deletes the sealed credential **locally** and logs exactly **"legacy credential deleted"**. It **never**
    calls `auth/delete_refresh_token`, or any revoke, on the legacy credential.
  - **Hub screen heartbeat** (`POST /v1/screens/{legacy_id}/seen`, legacy house only; G1). It reports from every mode,
    Legacy included. It gains two optional fields:
    - `credential: legacy | screen | person` (absent or null means unknown; an unrecognised value gets HTTP 422);
    - `client_level` (integer 1–99), the client's compiled `CLIENT_LEVEL`.

    **Every switch-over gate keys on capability, never on `app_version`.** This is the single normative copy; the
    operational detail is in the private runbook.
    - **Stage A** needs, for every registered house screen, `client_level ≥ 1`. During the transition, a row with no level
      also passes on a non-null `credential`, or on Android `app_version ≥ 1.10.6` (the first G1 build; covers the house
      builds released before `client_level`). That fallback is removed once every house screen reports a level.
    - **`final`** needs both of these for every registered house screen:
      1. `client_level ≥ 2` (during the transition, a non-null `credential` also counts), **and** the hub heartbeat reports
         `credential` of `screen` or `person`;
      2. the integration **confirms it from authentication**: a recent authenticated §5.2 heartbeat from that screen's own
         bound screen user, or from a person.

    **§5.2 carries no `credential` field.** The integration already knows the caller's principal from authentication, so a
    self-reported copy could only be wrong.
  - **Apple.** The legacy Keychain item is synchronizable, so deleting it on one device removes it from every device on the
    account. That's safe only because the gate above guarantees every device already holds its own credential. **Screen
    tokens and person tokens are stored this-device-only** (`kSecAttrSynchronizable` false, `…ThisDeviceOnly`
    accessibility). They never go into the synced legacy item.
  - **Server marking** (before P7). At §7.3b self-approval, the integration durably records on the screen binding the
    starter refresh token used (`starter_token_id`). It appears in the admin credential inventory as ids only. It's
    **revocable** only when all three hold:
    1. it's a **normal** (per-device, not long-lived) refresh token;
    2. no other screen binding records it;
    3. its last-used address is that screen's device.

    Otherwise it's withheld, with a reason: `long_lived`, `shared` or `address_mismatch`.
  - **P7 close sweep** (switch-over tool, authoritative). "Issued to house screens" means **recorded as `starter_token_id`
    on a binding**. It's never inferred from an admin's token list. The tool revokes each revocable recorded token and
    verifies it's gone. The receipt records `revoked`, `already_gone`, `withheld_long_lived`, `withheld_shared` and
    `withheld_address_mismatch`, by id and client name only.
  - **Deferred revoke: normal tokens only** (integration, daily, after `final`). A withheld (`shared` or
    `address_mismatch`) recorded **normal** token is revoked automatically once its `last_used_at` is more than **7 days**
    old after `final`, and no other active binding records it. For normal tokens, HA advances `last_used_at` on every
    access-token refresh, so it's a real usage signal.
  - **Long-lived tokens are never revoked automatically,** at `final` or later, whatever `last_used_at` says. HA updates that
    field only when the token is created, so it shows nothing about use; this was measured on HA 2026.11.1. They're listed in
    Settings → About → Legacy credentials (admin) with `created_at`, the client name and the note "Home Assistant doesn't
    track use of long-lived tokens", for an **optional** manual revoke.
    - On the legacy house that's the expected outcome. Nothing breaks if the token stays, so the maintainer has no required
      step.
    - Retiring it is optional cleanup, once the host tooling moves to its own scoped token.
  - **A token not recorded on any binding is never touched.**
- **After `final`:** rollback is a manual re-setup.
- **Crash recovery.** If a client loses the once-only token after `pair/poll` (it crashed before storing it), it **re-runs
  §7.3b with the same `legacy_id`**. Approval rebinds to the same `screen_id` and **revokes any token issued for that screen
  that never authenticated**. There's no re-poll window: a code's token is still returned only once (§7.2).


- Each paired screen (a wall panel, a TV or an Apple device) runs the §7.3b self-approval path from inside the app, using its
  existing admin credential.
- That gives the screen its own screen user and token. The app keeps the old admin credential **sealed** (above) and
  deletes it at `final`.
- TVs do this **in the background, install-only, never at night, and never while in use**.
- Apple devices signed in as a person keep their person sign-in.


**Crew.** The importer maps to existing Home Assistant people and never creates people. An unknown or untracked state
never means "away". Shared devices and wake schedules remain shared. Per-person data is limited to phone presence and
future preferences ([ROLES §3.1](ROLES.md)).


**Wake delay, cancel and launch set on existing installations.**
- With `legacy_v2` on, `wake_delay`, `wake_cancel` and `wake_set` dispatch your configured wake-delay, wake-cancel and
  launch-wake scripts with `return_response`.
  - They pass the caller's `legacy_id`, or the screen name, as `by`.
  - The script's `service_response` comes back unchanged as the action result, and the codes map 1:1.
- `launch.next_wake` is read from your configured next-wake sensor.
- **Screens never call these scripts themselves.** M-C quarantines script calls from screen users.


**Switch-over gate:**
- **Every house screen reports `contract: 3`** in its heartbeat. Until then the engine stays off (dry run).
- It runs only in a window the owner approves.

**Afterwards:**
- The mirror stays on for one release after the switch-over.
- Clients' v2 adapters (FE-W4 and FE-A3) are deleted after that.

## 12. API changes

- **Screen access:**
  - Screens are read-only users with per-screen tokens (FE-H8a).
  - `flightday/control` added.
  - `flightday.*` services refuse screens; screens use `flightday/action`.
- **Events** reach clients through `flightday/subscribe`; there's no `subscribe_events`.
- **Launch states** stay v2's six. `armed` is shown by `next_liftoff`, and Back to bed by `sleep_scope`.
- **Entity changes:**
  - `sleep_mode` is a binary_sensor.
  - `countdown_minutes` dropped.
  - `problem` replaces `ready`.
- **Services:** `wake_now` added. The comfort hold and resume services move to 3.1.
- **Volume:** the integration owns the alarm volume ramp.
- **Screen settings:** `screen/prefs` replaces wallhub `screens[id]`. The hub keeps its endpoints for the legacy house until
  the switch-over.
- **Screen ids** come from the connection's refresh token; screens never send their own id.
- **The model** lists entity ids by key (`entities`) and lists what to show (`lists`).
- **Core with zero roles** (14 Nov): `sleep_sound_on: screens` is the default without a speaker. Events carry
  `audio_screens`. Visual dawn and screen-only Goodnight are spelled out (§9.1, §9.6).
- **Integrations framing** (14 Nov):
  - `model.integrations` statuses, `lines` and `checks`;
  - the extension services `register_integration`, `post_line` and `report_check` (and their pairs);
  - label role hints;
  - all additive in 3.0. See INTEGRATIONS.md.

## 13. Open items

- **FE-H8** must validate the internal token-minting APIs on each pinned HA version. The staging rechecks are still
  owed: self-minting, refusal of custom events, read-only service behaviour.
- **FE-H8 second-agent security review.** Scope: pairing (§7), the `control` proxy (§1.4) and the projections (§6.1).
- **Speaker-mode liftoff alignment (§9.1)** needs one measurement on a real speaker before we describe its accuracy publicly.
