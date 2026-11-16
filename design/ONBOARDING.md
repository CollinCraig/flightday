# Onboarding (FE-D4)

*Design lead, 14 November 2026. Binding for FE-W6, FE-W8, FE-A5, FE-A6, FE-H8 (the approve page), FE-H9 and FE-S4 (the Concept
set). Contracts: [HA-API-V3.md](HA-API-V3.md), [ROLES.md](ROLES.md), [INTEGRATIONS.md](INTEGRATIONS.md),
[DEMO-HOUSE.md](DEMO-HOUSE.md). This describes the setup flow.*

**The promise on the first screen: "Your alarm clock and day, in one place."** The core (ROLES §5) works with **zero
devices**, and even without Home Assistant (standalone). Integrations (speaker, lights, thermostat…) are
offered **after** the core works, as "Add …", and never block it.

**Goal.** A stranger with Home Assistant goes from first launch to "Done. Next liftoff …" in **under 5 minutes** on their
first screen, and a person without Home Assistant in **under 1 minute** (standalone), and in **about 1 minute** on each screen after that. We publish that number only after gate G3 measures it (§8).

**Naming (the maintainer, 14 Nov).** The people who live in the home are the **Crew**, and each is a **crew member**. This is
the display term in UI, docs and copy. On the wire the field stays `people` (HA-API-V3 §0 glossary). Honesty beats theme:
where permissions are meant, say "Home Assistant admin", never "crew".

**Principles:**
1. **One decision per screen.** Good defaults are already selected, so the fastest path is pressing the primary button.
2. **Show value early.** By the end of S2 or S3 the person sees their own house, or the demo house.
3. **Skip is always allowed.** Every skipped step leaves a feature honestly off ("No thermostat chosen · comfort is off"),
   never broken.
4. **Ask for permissions only when they're needed.** Onboarding asks only for Local Network (iOS, to find HA) and
   notifications (the alarm). Calendar, HealthKit and camera live view are asked for later, when first used.
5. **Admins configure, everyone else joins.** A non-admin sees house settings read-only, with "Ask a Home Assistant admin to
   change this".
6. **Resumable.** Leaving mid-flow and coming back resumes at the same step. Nothing is written to HA until the step's
   primary button.
7. **Native everywhere.** The web onboarding serves the panel, Google TV and browsers. Apple platforms use SwiftUI. The copy
   (§6) and the steps are the same everywhere.

---

## 1. Flow

```
S1 Welcome ──Try the demo house──► Demo (DEMO-HOUSE) ──Leave demo──► S2
   │
   ├─Get started─► S2 Find HA ──Continue without Home Assistant──► Standalone: S7 Wake times (on this device) ─► S8 Done
   │                                                              (device calendar asked in S7; no sync, no house)
   │
   └─(HA chosen in S2)───► S3 Sign in ─┬─ phone / tablet / Mac / browser: S3a HA sign-in (OAuth)
                                                        └─ TV / Apple TV: S3b Pair · panel / tablet: S3b Pair (default) or S3a (admin, for setup)
                              S4 Flight Day for HA ── installed ─────────────────────────┐
                                 │ missing: install (admin) or Skip for now → core on this device + your HA dashboard │
                              S5 This screen (name, room)  [screens; phones skip]  ◄──────┘
                              S6 Integrations & devices    [first screen in a house; admin]
                              S7 Wake times                [first screen in a house; admin]
                              S8 Done (+ Preview the launch alarm)
Second screen in a configured house: S1 → S2 → S3 → S5 → S8          (≈ 1 minute)
Non-admin: S1 → S2 → S3 → S5 → S8, with S6/S7 shown read-only        ("Ask a Home Assistant admin…")
Apple TV with an iPhone already set up: S1 → "Use the setup from your iPhone" → S5 → S8
```

**"First screen in a house"** means `model.setup_complete` is false (HA-API-V3 §5.3). Any later screen skips S6 and S7.

**First-house setup needs an admin session** (HA-API-V3 §7.3b). Paired screens are never promoted:
- **TV and Apple TV:** pair (S3b). When the house isn't set up, the admin's approve page runs S6 and S7 in their browser.
- **Panel and tablet:** S3 offers **Pair this screen** (recommended) or **Sign in with Home Assistant** (for setup). After an
  admin sign-in and S8, the panel offers ▸**Switch to a screen account (recommended)**, which pairs, self-approves and
  discards the admin token, or **Keep signed in as {user}**.
- **Phone, Mac and browser:** S3a as usual. An admin runs S6 and S7 there.

## 2. Steps

Frames are drawn for the panel at 1920 × 1080. §3 covers the other devices. `[ ]` is a button, `( )` a choice,
`▸` default focus.

### S1 Welcome

```
┌───────────────────────────────────────────────────────────────────────────┐
│                                                                           │
│                      ◠ ⟋•   Flight Day                                    │
│              Your alarm clock and day, in one place                       │
│                                                                           │
│              ▸[ Get started ]               [ Try the demo house ]        │
│                                                                           │
│        Works on its own, or with Home Assistant 2026.1 or later           │
└───────────────────────────────────────────────────────────────────────────┘
```
- The lockup is the brand-surface exception (BRAND §7). It's static under Reduce Motion, and the trail draws in once
  (560 ms) only on the first launch.
- **Night rule:** a TV in the bedroom never shows S1 brightly at night. Between 21:00 and 06:00 local, S1 uses the dim
  Night palette and skips the animation.

### S2 Find Home Assistant

```
│  Find your Home Assistant                                                 │
│  ▸( Home  ·  homeassistant.local:8123  ·  2026.11.1 )                     │
│   ( Cabin ·  192.0.2.41:8123           ·  2026.10.3 )                     │
│   [ Enter an address ]                                        Searching…  │
│   [ Continue without Home Assistant ]   Alarm clock and calendar on this device │
```
- **Discovery:**
  - `_home-assistant._tcp` via NWBrowser (Apple) or NsdManager (Android), showing the TXT `location_name` and `version`;
  - in parallel, a probe of `http://homeassistant.local:8123`.
- **Order:** the most recent `version` first. An entry older than 2026.1 is shown disabled: "Needs 2026.1 or later · has
  2025.6".
- **Manual entry:** accepts a host or a URL. It adds `http://` and `:8123` when they're missing, and checks
  `/manifest.json`.
- **Empty after 8 s:** "No Home Assistant found on this network" · [Enter an address] · "Same Wi-Fi as Home Assistant?"
- **iOS:** our own explanation comes *before* the system Local Network prompt: "Flight Day looks for Home Assistant on your
  network. Nothing leaves your home."

### S3a Sign in with Home Assistant (phone, tablet, Mac, browser)

- A system auth session (ASWebAuthenticationSession on Apple, Custom Tabs on Android) opens HA's own login page:
  `client_id=https://flightday.app/`, `redirect_uri=flightday://auth-callback`.
  - **Browser served by HA:** a same-host OAuth redirect instead.
- **Returns:** a refresh token, stored in Keychain or the Android Keystore.
- **Then:** for clients signed in as a person, `flightday/screen/register` (HA-API-V3 §5.2).

**Errors:**

| Case | Copy | Action |
|---|---|---|
| Cancelled | "Not signed in" | [Try again] |
| HA can't reach flightday.app to verify the redirect | "Home Assistant couldn't check Flight Day's sign-in page" | [Other ways to connect] (HA-API-V3 §7.4) |
| Local-only user signing in remotely | "This account works only at home" | — |

### S3b Pair this screen (TV, panel, Apple TV)

```
│  Pair this screen                                                         │
│                                                                           │
│      7K3Q-M2          ┌──────┐   On your phone, approve "Living room TV"   │
│                       │ QR   │   in Home Assistant.                        │
│                       └──────┘   Or open Home Assistant → Notifications.   │
│                                                                           │
│  Code expires in 9:41               [ Other ways to connect ]             │
```
- **Protocol:** `pair/start`, then `pair/poll` every 3 s (HA-API-V3 §7).
- **The QR** encodes `http://<ha>/flightday/pair?code=7K3QM2`.
- **`name_hint`:** the device model plus a guess at the room, for example "Sony TV", or "Living room TV" when the HA area of
  a matching media_player is known.
- **Expiry:** at 0:00 the screen requests a new code automatically and says "New code".
- **Errors:**
  - 503 `pairing_disabled`: the integration is missing or too old. Show S4's missing state, with "Set it up from your phone
    or computer" and a QR to flightday.app/install.
  - 403 `not_local`: "This screen must be on the same network as Home Assistant".
- **Focus:** the code is plain text and not focusable. Default focus goes to [Other ways to connect], so pressing OK by
  accident does nothing harmful.

**The approve page** (`/flightday/pair`, served by the integration; the admin's phone):

```
│  Living room TV wants to join Flight Day                                  │
│  Code 7K3Q-M2 · Android TV · 192.0.2.55                                   │
│  Name   [ Living room TV            ]                                     │
│  Room   [ Living room            ▾ ]                                      │
│  TV     [ Living room TV         ▾ ]   (TVs only; pre-filled from the room)│
│  Can control   ( This room ) (●The house ) ( Nothing )                    │
│  ▸[ Approve ]        [ Deny ]                                             │
```
- **Control default:** `house` for panels and TVs; the picker labels it in plain words (ROLES §3.3 `control`).
- **TV:** for TV screens, the `tvs[]` entry in the chosen room is pre-filled. With several, the admin picks one; with none, the field is null. This sets `screens[].tv`, which room scope and bring-to-front use.
- **The code** must match what the screen shows: "Make sure the screen shows 7K3Q-M2".

### S4 Flight Day for Home Assistant

`flightday/info` reports whether the integration is installed, and its version.

**Installed and compatible:** an inline check, "Flight Day for Home Assistant 1.0.0 ✓", then continue automatically after
1 s.

**Missing:**
```
│  Add Flight Day to Home Assistant                                         │
│  It runs the launch alarm, Goodnight and comfort for the whole house.     │
│  You install it once.                                                     │
│                                                                           │
│   1  Open in HACS         [ Open ]   (QR on TV)                           │
│   2  Restart Home Assistant                                               │
│   3  Add Flight Day       [ Open ]   (QR on TV)                           │
│                                                                           │
│   ▸[ I've done this ]                         [ Skip for now ]            │
```
- **Links:**
  - `https://my.home-assistant.io/redirect/hacs_repository/?owner=CollinCraig&repository=flightday-ha&category=integration`
  - `https://my.home-assistant.io/redirect/config_flow_start/?domain=flightday`
- **No HACS** (`get_config.components` lacks `hacs`): step 1 becomes "Install HACS first", linking to the HACS docs, with
  the note "about 5 minutes, once".
- **While waiting:** the app polls `flightday/info` every 5 s. During HA's restart it shows "Home Assistant is restarting ·
  reconnecting".
- **Non-admin:** "Ask a Home Assistant admin to add Flight Day" · [Skip for now].
- **Skip for now:** **the core runs on this device**, with the local alarm, Today and weather, as in standalone mode, **plus** the
  person's HA dashboard (lights, scenes, media, weather, calendar, Space). Home gets a card:
  "Turn on the launch alarm and Goodnight · Add Flight Day for Home Assistant".
- **Too old:** "Update Flight Day for Home Assistant · 1.0.0 or later" (`min_client`, HA-API-V3 §0).

### S5 This screen

```
│  Where is this screen?                                                    │
│  Name  [ Living room TV       ]                                           │
│  Room  ▸( Living room ) ( Bedroom ) ( Kitchen ) ( Office ) ( Other… )     │
│  At night  ( Dark ) (●Dim ) ( Stay on )                                   │
│  Wakes me up  [ On ]   (bedroom screens: on · others: off)                │
```
- **Pre-filled:**
  - by S3b's approval (paired screens);
  - by `screen/register` (signed-in clients);
  - or by the area of a matching device.
- **Defaults** follow ROLES §3.3 (`night`, `alarm`). Choosing Bedroom turns on "Wakes me up" and sets Dark.
- **Phones skip S5.** They get a single toggle in S8 instead: "This iPhone wakes me on quiet launches", which sets
  `wakes_person`.

### S6 Integrations & devices (first screen in a house; admin)

**Core first, then "Add more".** The top card is always **Your alarm clock**. It's complete with zero devices and shows
where sound and dawn will happen:
- "Alarm and sleep sounds play on this screen · dawn on this screen" when nothing was found;
- "Bedroom speaker found · alarm sound and volume [Use it]" when a speaker was found.

Below it, **Add more** lists the integrations whose devices were found, each with [Use it] / [Not now]. Integrations with
nothing found collapse into one line: "Add later in Settings → Integrations: speaker, lights, thermostat, vacuum…".
**[Looks right] is always enabled**, and a house with nothing found finishes S6 in one tap. This is the bare-minimum
synthetic home: a fresh HA with only a calendar.


This is where the integrations framing shows up first. Each card is an integration (INTEGRATIONS §2), together with the
devices its roles suggest, taken from `flightday/roles/suggest`.

```
│  Your house, set up                                       7 integrations on│
│ ┌ Launch alarm ─────────────── On ┐ ┌ Goodnight ───────────────── On ┐    │
│ │ Bedroom speaker · In Bedroom ·  │ │ Thunderstorm on Bedroom speaker│    │
│ │ can set volume       [ Change ] │ │ Lights off: all · Porch lights │    │
│ │ Wake light: Bedroom lamp        │ │                     [ Change ] │    │
│ └─────────────────────────────────┘ └────────────────────────────────┘    │
│ ┌ Comfort schedule ────────── Off ┐ ┌ Robot vacuum ────────────── On ┐    │
│ │ Hallway thermostat · heats and  │ │ Robot vacuum · has a map       │    │
│ │ cools        [ Turn on ]        │ │                                │    │
│ └─────────────────────────────────┘ └────────────────────────────────┘    │
│  Weather · Cameras · Room readings · Space · Countdowns  ……… On           │
│  House check · AI brief · Flight Plan · Builder desk ………… Off             │
│                                  ▸[ Looks right ]     [ Skip ]            │
```
- **Cards:**
  - Integrations with role choices get full cards: launch alarm, Goodnight, comfort schedule, robot vacuum, cameras, room
    readings, weather.
  - The rest are summary lines.
  - Each card shows the suggestion's `summary` (ROLES §6.4).
- **Low-confidence and asking suggestions** (`ask: true`) get a caution dot and open first: "Two thermostats found · which
  one?"
- **[Change]** opens a role picker. The candidates come first, then "Other…", which shows every entity of the role's domain,
  then "None".
- **Off by default** (ROLES §6.3 `modules`): the comfort schedule, Systems check, the AI integrations and the Builder desk.
  - The comfort schedule shows [Turn on] when a thermostat was found.
  - AI integrations show "Needs setup · Choose an AI model in Home Assistant" when no AI Task exists.
- **[Looks right]** writes one `flightday/config/update` with all picks (`source: auto`) and the module switches.
- **[Skip]** writes the suggestions anyway, with all modules at their defaults. Skipping never leaves the house
  unconfigured.

### S7 Wake times (first screen in a house; admin)

```
│  When do you wake up?                                                     │
│  Mon–Fri    [  7:00 AM  ]   Alarm [ On  ]    Bedtime target 11:00 PM      │
│  Saturday   [  8:30 AM  ]   Alarm [ Off ]                                 │
│  Sunday     [  8:30 AM  ]   Alarm [ Off ]                                 │
│  Crew   (●Everyone)  ( Sam )  ( Riley )        who wakes with the alarm  │
│                                 ▸[ Save ]          [ Later ]              │
```
- **Groups** are the Sleep Schedule's (PARITY R2.11). ±15 min on D-pad; a wheel or picker on touch and Apple; 12 or 24 h per
  `time_format`.
- **Bedtime targets** show wake − 8 h and say *target*. They never trigger anything (product rule).
- **Crew** appears only with 2+ crew members; it sets every `crew_<day>`.
- **Writes:** `flightday/action set` for each changed key.
- **Notifications (iPhone, Watch):** asked here, with "The launch alarm uses notifications to wake you on this iPhone".
  Skipping is fine; screens still ring.

### S8 Done

```
│                  Done. Next liftoff Mon 7:00 AM.                          │
│                                                                           │
│        ▸[ Preview the launch alarm ]   60 seconds · this screen · quiet   │
│         [ Go to Home ]                                                    │
│                                                                           │
│   Add another screen: open Flight Day on it.                              │
│   Change anything later in Settings → Integrations.                       │
```
- **Preview** runs `flightday/action test_alarm` with `seconds: 60` and this screen only (HA-API-V3 §9.8). It's refused
  for bedroom screens, so a bedroom screen runs a **local-only** preview instead: no HA call, at the app's own quiet level.
- **The alarm off everywhere:** "Done. Alarm off · turn it on in Settings".
- **Phones:** the "This iPhone wakes me on quiet launches" toggle (S5 note), then "Add a Lock Screen widget" as a hint
  (not a sheet).
- **Mac:** "Flight Day is in your menu bar" with a pointer.

## 3. Per device

| Device | Steps | Style and input notes |
|---|---|---|
| iPhone | S1–S3a, S4, S6–S8 (S5 replaced by the S8 toggle) | SwiftUI paged flow, large titles, bottom primary button, Dynamic Type to AX5. Pickers are native wheels |
| iPad | S1–S8 | Two-column cards in S6; portrait and landscape; a pointer works |
| Mac | S1–S3a, S4, S6–S8 | One setup window, 720 × 560, Setup Assistant style, with Back and Continue in the bottom bar. Keyboard: Return continues, Esc goes back |
| Apple TV | S1 → handoff or S3b → S5 → S8 | Focus engine; Siri Remote: click selects, Menu goes back. The QR is shown at 300 pt or more. Handoff screen: "Use the setup from your iPhone · Continue as Home" (iCloud Keychain `connection.v1`) |
| Watch | none | "Set up Flight Day on your iPhone". The config arrives over WatchConnectivity |
| Android panel / tablet | S1–S8 | Web onboarding, touch-first, 44 dp targets. S3 offers Pair (default) or Sign in with Home Assistant (Custom Tabs, for setup); after an admin sign-in, S8 offers switching to a screen account. After S8: an optional "Make Flight Day this screen's home" (RoleManager HOME), and the exact-alarm and battery exemptions with one line each. Root extras are detected silently |
| Google TV | S1, S2, S3b, S4 (QR links), S5, S8 | Web onboarding with D-pad focus (existing focus engine). Back returns one step. Nothing autoplays sound. The screensaver offer appears after S8 |
| Browser (kiosk, old tablet) | S1, S5, S8 when served from HA's `/flightday/`; otherwise S1–S8 | Same-host OAuth; works on Fire tablets |
| HA itself (config flow) | Form 1: "Flight Day" with home name and **"Who's in the crew?"** (multi-select HA persons). Form 2: roles pre-filled from suggest, in HA's own selectors. Form 3: done | HA's native forms. The options flow edits roles, modules (the integrations), hub and AI. The apps offer the same steps in a friendlier form |

**Standalone (no HA) by device:**
- iPhone, iPad, Mac, Android panel or tablet, Google TV: the full core.
- Apple TV: alarm, weather and Space, with **no calendar** (tvOS has no EventKit).
- Watch: follows the iPhone.
- Browser: alarm, weather and Space while the tab stays open, with no device calendar.

## 4. Accessibility

- **Labels:** every control has a spoken label that reads like its copy, for example "Pair code 7 K 3 Q, M 2" (spelled
  out) and "Alarm, Monday to Friday, on".
- **Focus order** follows reading order. On TV, default focus never lands on a destructive or irreversible action.
- **Contrast:** at least 4.5:1 (BRAND §3). Status uses both text and colour, never colour alone.
- **Reduce Motion:** no lockup animation; instant transitions.
- **Timing:** the only limit is the pairing code, and it renews itself. No step times out.

## 5. Writes to HA, by step

| Step | Calls |
|---|---|
| S3a | OAuth, then `flightday/screen/register` (if the integration is present) |
| S3b | `pair/start`, `pair/poll`; on the phone: `pair/list`, `pair/approve` |
| S4 | `flightday/info` (polling) |
| S5 | `flightday/action set screen_<id>_night`, `screen_<id>_alarm`. A name or area change for a paired screen goes through `config/update` when the person is an admin; otherwise the values from approval stand |
| S6 | `flightday/roles/suggest`, then one `flightday/config/update` with `mark_setup_complete: true`:<br>• **Looks right:** `accepted` = every role the person didn't open with [Change] and that wasn't `ask: true`<br>• **Skip:** `accepted` = every role<br>Confirmed `ask` roles and changed roles are stored as `user` |
| S7 | `flightday/action set` for `wake_<day>`, `alarm_<day>`, `crew_<day>` (entities, not config; HA-API-V3 §5.4) |
| S8 (panel after an admin sign-in) | Optional switch to a screen account: `pair/start` → `pair/approve` (self) → `pair/poll` → `auth/delete_refresh_token` |
| S8 | `flightday/action test_alarm` (optional) |

## 6. Copy deck

These follow BRAND §2: plain first, numbers over adjectives, no exclamation marks, sentence case.

| Key | Text |
|---|---|
| s1.title | Flight Day |
| s1.subtitle | Your alarm clock and day, in one place |
| s1.get_started | Get started |
| s1.connect | Connect Home Assistant (S2, when HA is found) |
| s1.demo | Try the demo house |
| s1.requires | Works on its own, or with Home Assistant 2026.1 or later |
| s1.tv_hint | New to Flight Day? Start on your phone or computer · flightday.app/install (TV and panel only) |
| s2.title | Find your Home Assistant |
| s2.searching | Searching… |
| s2.none | No Home Assistant found on this network |
| s2.none_hint | Same Wi-Fi as Home Assistant? |
| s2.manual | Enter an address |
| s2.standalone | Continue without Home Assistant |
| s2.standalone_note | Alarm clock and calendar on this device. Connect Home Assistant any time. |
| standalone.calendar | Show your calendar on Today? (asks for calendar access) |
| standalone.import | Use this device's wake times for the house? |
| s2.too_old | Needs 2026.1 or later · has {version} |
| s2.local_network | Flight Day looks for Home Assistant on your network. Nothing leaves your home. |
| s3a.cancelled | Not signed in |
| s3a.redirect_failed | Home Assistant couldn't check Flight Day's sign-in page |
| s3b.title | Pair this screen |
| s3b.body | On your phone, approve "{name}" in Home Assistant. |
| s3b.body2 | Or open Home Assistant → Notifications. |
| s3b.expires | Code expires in {m}:{ss} |
| s3b.new_code | New code |
| s3b.not_local | This screen must be on the same network as Home Assistant |
| s3b.setup_hint | After approving, finish setting up the house on that phone. It takes about 2 minutes (shown when `setup_complete` is false) |
| s3.touch_pair | Pair this screen |
| s3.touch_signin | Sign in with Home Assistant |
| s3.touch_signin_note | For setting up the house. You can switch this screen to a screen account afterwards |
| approve.setup | This house isn't set up yet · Set it up now (about 2 minutes) |
| s8.switch | Switch to a screen account (recommended) |
| s8.switch_note | Shared screens shouldn't stay signed in as you. This panel keeps working, and controls follow its screen settings |
| s8.keep | Keep signed in as {user} |
| s3b.other | Other ways to connect |
| approve.title | {name} wants to join Flight Day |
| approve.match | Make sure the screen shows {code} |
| approve.control | Can control |
| approve.control.room / house / none | This room / The house / Nothing |
| s4.ok | Flight Day for Home Assistant {version} |
| s4.title | Add Flight Day to Home Assistant |
| s4.body | It runs the launch alarm, Goodnight and comfort for the whole house. You install it once. |
| s4.hacs_missing | Install HACS first · about 5 minutes, once |
| s4.restarting | Home Assistant is restarting · reconnecting |
| s4.non_admin | Ask a Home Assistant admin to add Flight Day |
| s4.update | Update Flight Day for Home Assistant · {min} or later |
| s4.skip | Skip for now |
| tier1.card | Turn on the launch alarm and Goodnight · Add Flight Day for Home Assistant |
| s5.title | Where is this screen? |
| s5.wakes | Wakes me up |
| s6.title | Your house, set up |
| s6.count | {n} integrations on |
| s6.ask | {count} {things} found · which one? |
| s6.none_thermostat | No thermostat found · comfort stays off |
| s6.ai_needs | Choose an AI model in Home Assistant |
| s6.confirm | Looks right |
| s7.title | When do you wake up? |
| s7.bedtime | Bedtime target {time} |
| s7.crew | Crew |
| s7.crew_hint | Who wakes with the alarm |
| crew.title | Crew |
| crew.everyone | Everyone |
| crew.member / crew.members | crew member / crew members |
| crew.add | Add a crew member in Home Assistant → People |
| crew.wakes | Joins Everyone launches |
| crew.phone | {name}'s phone wakes them on quiet launches |
| crew.private | Only in {name}'s briefing |
| crew.quiet_fallback | Quiet launch · needs {name}'s phone · full launch instead |
| s7.notify | The launch alarm uses notifications to wake you on this iPhone |
| s8.title | Done. Next liftoff {day} {time}. |
| s8.title_off | Done. Alarm off · turn it on in Settings |
| s8.title_standalone | Done. Next liftoff {day} {time} · on this device |
| s6.core_title | Your alarm clock |
| s6.core_screens | Alarm and sleep sounds play on this screen · dawn on this screen |
| s6.core_speaker | {speaker} found · alarm sound and volume |
| s6.add_more | Add more |
| s6.add_later | Add later in Settings → Integrations: speaker, lights, thermostat, vacuum… |
| s6.use_it / s6.not_now | Use it / Not now |
| s8.preview | Preview the launch alarm |
| s8.preview_note | 60 seconds · this screen · quiet |
| s8.another | Add another screen: open Flight Day on it. |
| s8.later | Change anything later in Settings → Integrations. |
| s8.quiet_phone | This iPhone wakes me on quiet launches |
| removed | This screen was removed from Flight Day |

## 7. The Concept set for the site (FE-S4)

These are Concept frames for flightday.app **before the real screens exist**. When a real or sample capture of a step
exists, it replaces that frame. Each frame:
- is labelled **Concept**;
- uses demo-house content, with the copy deck above;
- uses the in-app look of the default theme, not brand colours (BRAND scope);
- is **never** used in store screenshots.

| # | Frame | Device mock | Content |
|---|---|---|---|
| C1 | S1 Welcome | iPhone and panel side by side | As drawn |
| C2 | S2 Find HA | iPhone | Two discovered houses ("Home", "Cabin"), using RFC 5737 example addresses |
| C3 | S3b Pair this screen | Google TV, with the iPhone approve page beside it | Code 7K3Q-M2, "Living room TV" |
| C4 | S4 Add Flight Day | Mac | The three steps, HACS present |
| C5 | S6 Integrations & devices | iPad landscape | The demo house: 7 integrations on, the comfort schedule offering [Turn on] |
| C6 | S7 Wake times | iPhone | Mon–Fri 6:45 AM on, weekends off, Sam and Riley |
| C7 | S8 Done | Panel | "Done. Next liftoff Mon 6:45 AM." |
| C8 | Settings → Integrations | Mac | INTEGRATIONS §3.2, including the third-party "Bin day" row |

**Sizes:**
- 1600 × 1000 WebP plus a PNG for press, each with a dark and a light page background.
- The device frames are simple outlines, not Apple or Google marketing artwork.

## 8. Gate G3: the stranger test

The claim rests on this test, so nothing about onboarding time is published before it passes (D18).

- **Setup:**
  - staging HA on the Mac mini, with HACS installed and the integration **not yet** installed;
  - a fresh iPhone simulator on the MacBook, run as the only heavy job;
  - a fresh Google TV emulator on Omarchy or StarkPC;
  - a tester who hasn't seen the app, given only the site's `/install` page.
- **Runs:**
  1. iPhone first screen, timed from first launch to S8.
  2. The integration's HACS install and restart are timed as their own segment.
  3. Google TV as the second screen, timed from first launch to S8.
  4. Repeat once with the integration already installed.
- **Bare-minimum runs** (the core principle):
  - **(5) Standalone:** a fresh iPhone simulator and a fresh Android tablet, with **no HA**, to "Done. Next liftoff" in
    **≤ 1:00**, then a 60-second preview that rings with device audio and visual dawn.
  - **(6)** A staging HA shaped like `fixtures/synthetic-homes/bare-minimum.json` (calendar only, no devices). S6 is
    finished in one tap, and the alarm rings on the screen.
- **Pass:**
  - iPhone, integration already installed: **≤ 5:00**, with no step needing help;
  - Google TV second screen: **≤ 2:00**;
  - HACS install segment: recorded (it's what we tell people), no target.
- **Publish:**
  - Record the times in NOTES and on HQ.
  - `/install` and the posts quote the measured numbers, for example "About 3 minutes once Flight Day is installed in Home
    Assistant".
- **Measuring without telemetry (D16):** a debug overlay, `?onboarding_timer=1` or `-FDOnboardingTimer YES`, shows the
  time per step on the device. Nothing is sent anywhere.
