# Flight Day — brand kit

*Design lead, 14 November 2026. Replaces the name "Omarchy Wall".*

**Flight Day** is launch control for your home and yourself: the launch alarm and countdown, the morning briefing,
the Goodnight routine, Smart Comfort, the space feed and AI planning. It runs on an Android wall panel, Sony Google
TVs and native Apple apps.

**Tagline:** *Every day is a flight day.*
Secondary line, for store subtitles and the site header: *Launch control for your home and your day.*

**Scope.** This kit governs **brand surfaces**: the app name, app icons, launch screens, the TV banner, Top Shelf,
the HQ page, the future site (flightday.app), docs, the owner's manual and store listings. **It does not re-theme the
apps.** In-app themes (Tokyo Night, Starship, Liquid Glass, Console), Night colours and the type scale stay as
`PARITY.md` R2 defines them. Apple keeps SF and its materials; the web keeps Inter. A "Flight Day" in-app theme
could come later as its own design ticket. It is not part of the rename.

---

## 1. The name

| Rule | Right | Wrong |
|---|---|---|
| Two words, both capitalised | **Flight Day** | FlightDay, Flightday, Flight day, FLIGHTDAY |
| Possessive | Flight Day's briefing | Flight Days briefing |
| In running text, name it once, then say "the app" or name the feature | "Flight Day starts the countdown at 06:50. The briefing follows liftoff." | "Flight Day's Flight Day alarm…" |
| Uppercase only when a style forces it, and keep the space | FLIGHT DAY | FLIGHTDAY |
| Lower-case "flight day" only as the common noun in the tagline | *Every day is a flight day.* | — |
| Machine slugs (never shown in the UI) | `flightday` (flightday.app, `CollinCraig/flightday`) | `flight-day`, `flight_day` |
| No abbreviation in the UI | Flight Day | FD (FD is an internal ticket prefix only; the web's `.fd` class is the Flight Director screen) |
| Stands alone next to Morrowdock | Flight Day · Morrowdock | "Morrowdock Flight Day", "Flight Day by Morrowdock" |

"Flight Day" has 10 characters. That fits the Watch app name, the Android TV launcher label, the Siri phrase
("Flight Day goodnight") and a 30-character App Store name, so no short form is needed.

**Don't confuse with Omarchy.** Omarchy is the Linux distribution on the maintainer's laptop. The "Omarchy laptop" device
row, the "Omarchy wallpaper" credits and "a daily brief written on Omarchy" refer to that OS. They are **not** the
product name and stay as written.

## 2. Voice

Flight Day talks like a calm flight controller who also likes you: brief, specific and warm. **Plain first, theme
second.** Every line must make sense to someone who has never seen a launch.

Principles:
1. **Numbers over adjectives.** "Rain from 08:10, light" beats "Looks a bit wet out there!"
2. **At most one mission word per line,** and only where the table below allows it.
3. **Honesty beats theme.** Stale data says "as of 06:10". Missing data says what's
   missing. A theme word never covers for unknown data.
4. **Errors are plain.** Write "Can't reach Home Assistant · retrying", never "Houston, we have a problem".
5. **Night is quiet.** Night overlay copy is labels and values only, with no theme words. The bedroom is not a stage.
6. **Sentence case** everywhere, except `LIVE`. Times follow the shared 12/24-hour setting (PARITY R2.14).
7. **Warm, never cheesy.** No exclamation marks in system copy, no rocket emoji, no "Blast off!", and the person is
   never "commander", "astronaut" or "cadet". "Cadet" belongs to Morrowdock's academy anyway.

### 2.1 Mission vocabulary: where each word may appear

*Extended by [THEME-LEXICON.md](THEME-LEXICON.md) (14 Nov), which adds Systems check, Caution/Warning, Cabin climate, Flight Log,
Mission Log, Pre-launch checklist, Solo flight and Comms, and rules on every other candidate.*

These extend the glossary in `PARITY.md` §3, which still binds. The five areas keep their names:
**Home · Space · House · Night · Status**.

| Word | Means | Use it for | Not for |
|---|---|---|---|
| **T-minus / T-plus** | Time to or since an event | Every countdown: launches, the launch alarm, the briefing header. Formats per PARITY §3 (`T-3d 19h`, `T-11:39:19`, `T-04:12`, `T+06`). | Durations that aren't countdowns ("sleep 7 h 12 m") |
| **Liftoff** | The wake moment | Alarm screens and snoozed state ("Snoozed · liftoff 07:57"), already in the glossary | Launch events in the space feed (use the launch's real status) |
| **Go / No-Go** | The morning briefing verdict, one line at the top | **Go**: every input is fresh and nothing is flagged. **No-Go: \<reason\>**: only for something that really changes the morning, such as a severe weather alert, Home Assistant offline, a door or leak alarm, or a first event earlier than the wake time. When inputs are stale or missing, give **no verdict**. Show "Checks incomplete · weather as of 06:10" instead. | Decoration. It's never "Go" by default. Never a whole-day judgement about the person. |
| **Telemetry** | Live readings from the house | The heading of the House-area section that lists room sensor readings (temperature, humidity, air). Rows stay plain: "Bedroom · 71° · 48%". The ISS ALT/VEL strip is already telemetry. | Smart Comfort's "Rooms" list, which keeps "Rooms"; Status meters ("Plan limits") |
| **Flight Plan** | The AI-made plan for a day | The AI planning surface, when it ships: today's or tomorrow's plan built from the calendar, coursework and routines | Calendar lists ("Today", "Tomorrow" stay) or the Comfort schedule |
| **Debrief** | The evening look back | Heading of the Goodnight summary: what happened today, plus tomorrow's first event and the wake time | Sleep data ("Last night" stays) |
| **Crew** | The people who live in the home (each one a crew member) | Settings → Crew, onboarding "Who's in the crew?", the per-launch crew chips ("Crew: Everyone") | Addressing a person ("Morning, crew!"), permissions (say "Home Assistant admin"), presence or security copy |
| **Flight Director** | The pre-stream launch screen | Unchanged (glossary). It is **not** the AI persona, so the term keeps one meaning. | AI planner naming |

Go/No-Go, Telemetry heading and Debrief are **copy for features that partly exist**. They're follow-up tickets
and not part of the rename. Flight Plan waits for the AI planning feature.

### 2.2 Examples

| Moment | Write | Don't write |
|---|---|---|
| Alarm countdown | T-04:12 · liftoff 06:50 | 4 minutes until BLAST OFF! 🚀 |
| Briefing verdict | Go. Dry until 18:00 · first event 09:30 | All systems go, commander! |
| Briefing, real blocker | No-Go: severe thunderstorm warning until 09:00 | Mission scrubbed!! |
| Briefing, stale input | Checks incomplete · weather as of 06:10 | Go (with stale data underneath) |
| Goodnight | Debrief · 3 events done · tomorrow 09:30 Lab · wake 07:00 | Mission accomplished, crew! |
| Error | Can't reach Home Assistant · retrying | Houston, we have a problem |
| Empty state | Nothing on the calendar tomorrow | Clear skies ahead, astronaut ✨ |
| Store subtitle | Launch control for your home and your day | The ultimate space-powered smart-home experience |

## 3. Colour

Brand tokens use the `--fd-` prefix (Swift: `FDBrand`). Dark is the default, because the product is dark-first.
Contrast ratios below are computed WCAG 2.x values. Every text token is ≥ 4.5:1 on all three of its surfaces.

### 3.1 Dark (default)

| Token | Hex | On bg / surface / raised | Use |
|---|---|---|---|
| `--fd-night` (bg) | `#0A0E1A` | — | Page background, launch screens, TV banner |
| `--fd-surface` | `#11172A` | — | Cards |
| `--fd-raised` | `#1A2238` | — | Buttons, wells |
| `--fd-line` | `#262E45` | non-text | Hairlines, borders |
| `--fd-ink` | `#F1F3F9` | 17.4 / 16.0 / 14.2 | Titles, the mark's strokes ("Moon") |
| `--fd-body` | `#C9CFE0` | 12.4 / 11.4 / 10.1 | Body text |
| `--fd-muted` | `#A3ACC6` | 8.5 / 7.9 / 7.0 | Secondary text |
| `--fd-faint` | `#838DAA` | 5.8 / 5.4 / 4.8 | Timestamps, "as of" |
| `--fd-ignition` (accent) | `#FF8A3D` | 8.2 / 7.6 / 6.7 | Signature colour: the sun, primary buttons, links on brand pages. Text on it: `--fd-night` (8.2:1) |
| `--fd-daybreak` | `#FFC56B` | 12.3 / 11.4 / 10.1 | Highlights, top of the sun gradient |
| `--fd-horizon` | `#6E9BFF` | 7.2 / 6.6 / 5.9 | Cool counterpoint: info, secondary links |
| `--fd-go` | `#4CC38A` | 8.7 / 8.0 / 7.1 | Go, good |
| `--fd-hold` | `#FF6B6B` | 6.9 / 6.4 / 5.7 | No-Go, Hold, live, failure |
| `--fd-caution` | `#F2C14E` | 11.5 / 10.6 / 9.4 | Stale, warnings |

### 3.2 Light

| Token | Hex | On bg / surface / raised | Use |
|---|---|---|---|
| `--fd-night` (bg, "Daylight") | `#F4F5F9` | — | Page background |
| `--fd-surface` | `#FFFFFF` | — | Cards |
| `--fd-raised` | `#E9ECF3` | — | Buttons, wells |
| `--fd-line` | `#D9DDE7` | non-text | Hairlines |
| `--fd-ink` | `#0D1222` | 17.1 / 18.6 / 15.8 | Titles, the mark's strokes |
| `--fd-body` | `#2C3449` | 11.4 / 12.4 / 10.5 | Body |
| `--fd-muted` | `#4A536B` | 7.0 / 7.7 / 6.5 | Secondary |
| `--fd-faint` | `#5F6880` | 5.1 / 5.6 / 4.7 | Timestamps |
| `--fd-ignition` (text) | `#B4470C` | 5.0 / 5.5 / 4.6 | Accent text and links. White text on it: 5.5:1 |
| `--fd-ignition-graphic` | `#E2661F` | non-text | The sun in the on-light mark. Never use it for text. |
| `--fd-daybreak` | `#8A5A00` | 5.4 / 5.9 / 5.0 | Highlights |
| `--fd-horizon` | `#2F5BD3` | 5.4 / 5.9 / 5.0 | Info, secondary links |
| `--fd-go` | `#1B7A4C` | 4.9 / 5.3 / 4.5 | Go |
| `--fd-hold` | `#C0302E` | 5.2 / 5.7 / 4.8 | No-Go, Hold |
| `--fd-caution` | `#8A6400` | 4.9 / 5.4 / 4.6 | Stale, warnings |

### 3.3 Icon-only colours

Sky `#05070F → #0C1328 → #1A2547` · ground `#1A1420 → #0A0D18 → #05070D` · dawnline (horizon stroke) `#FFD9A8` ·
craft glow `#FFE3B8` · sun gradient `#FFC56B → #FF8A3D`.

### 3.4 Colour rules

- **Semantic meanings match the apps** (PARITY R2.4): red = live/hold, orange = time-critical, yellow = stale/caution,
  green = good. On brand pages there is no "time-critical" role, so Ignition orange is free to be the accent there.
  **Inside the apps, the brand orange appears only in the icon and the launch screen.** The in-app accent stays the
  theme's own.
- **Night stays red/amber on black** (PARITY §2.2). The mark, the icon and Ignition never appear in the Night area,
  the night overlay or on any screen while sleep mode is on. That includes app cold starts (Android splash, see the
  rename plan FD-W2).
- **Morrowdock guardrail:** no lavender (`#B49BEF`, `#5E48C0`), no sky terminal blue (`#8CCCE7`) and no
  charcoal/pale/paper set. Our signature is a warm dawn orange on navy; theirs is lavender. Keep them apart.

## 4. Type

| Role | Family | Notes |
|---|---|---|
| Wordmark | **Inter SemiBold**, outlined | wght 620, opsz 32, tracking −1.2 %, manual kerning D–a −10 and a–y −14 (font units). Always use the SVG; never retype it. |
| Display / headings (HQ, site, manual, store art) | **Inter Display** SemiBold (Inter variable, opsz high) | Tracking −1 % to −2 % at large sizes |
| Body | **Inter** Regular/Medium | Already shipped in `web/fonts`, OFL |
| Telemetry, countdowns, times | **JetBrains Mono** Medium/Bold, tabular, slashed zero | T-minus, clocks, coordinates. Already shipped, OFL |
| Apple apps | Unchanged: **SF Pro** + JetBrains Mono for telemetry (PARITY §2.3) | Brand type doesn't override Dynamic Type |

One sans and one mono, both open source and both already in the codebase. No serif, which keeps it clear of
Morrowdock's Source Serif 4.

## 5. Iconography

- **UI icons don't change.** The web keeps the `js/icons.js` line set and Apple keeps SF Symbols.
- New brand-page pictograms follow the mark: a 24-unit grid, a 2-unit stroke, round caps and joins, flat fills, and
  no perspective or cutaway sections (the cutaway look belongs to Morrowdock).
- No mascot or character. No rocket-body drawings. The ascent trail and craft dot are the only "vehicle" in the
  brand.
- **Ads and motion pieces** (amended 14 Nov 2026, maintainer's decision) may show generic, non-branded launch vehicles and launch
  imagery: our own 3D or animation, or the real in-app rocket. Nothing identifiable as a real company's or agency's
  vehicle, and no logos. The mark, logo, icon and lockup stay rocket-free: dawn, trail and craft. The bullet above still
  governs brand marks and brand pages.
- Watch complications use the **mono mark**, tinted by the system. Optionally export it later as a custom SF Symbol
  template (two layers: sun and horizon + trail + craft).

## 6. The mark: "Daybreak Ascent"

A half sun rising on a horizon. An ascent trail lifts vertically off the horizon, pitches over east like a real
gravity turn, and ends in a small craft just ahead of its trail. It reads two ways: as a **launch at dawn** and as
**the arc of a day**. Both meanings are the name.

Geometry, on a 100 × 100 grid (`brand/flightday-mark.svg`):

| Part | Spec |
|---|---|
| Sun | Half disc, centre (56, 72), r 20. Its flat base sits 4.5 units clear of the horizon stroke. |
| Horizon | Line y = 80, x 10 → 90, stroke 7, round caps |
| Ascent trail | Cubic `M18 70 C18 44 41 23 78 19`, stroke 7, round caps. It starts 3 units above the horizon. |
| Craft | Circle (88.5, 17.5), r 5.5. The gap to the trail's end is deliberate. |
| Stroke weight | 7 / 100. Tested at 16, 20, 24, 32, 48 and 96 px on dark and light. |

- **Clear space:** one craft diameter (11 units) on every side.
- **Minimum size:** 16 px for the mark and 20 px of height for the lockup. Below that, use the mark alone.
- **Colours:** on dark, Moon `#F1F3F9` strokes with an Ignition `#FF8A3D` sun. On light, Night ink `#0D1222` with
  a `#E2661F` sun. Mono uses `currentColor`.
- **Don't** rotate, stretch, outline, add flames or a rocket body, put gradients on the small mark (gradients belong
  only in the app icon), set it on a busy photo without a scrim, or combine it with Morrowdock's marks.
- **In-app Ambient never moves the clock visibly** (PARITY R2.21): one fixed position and size, and burn-in handled by an
  invisible drift of 3 px or less. Brand motion never touches the in-app clock.
- **Motion (optional, boot or brand pages only):** the trail draws in over 560 ms on the shared ease
  `cubic-bezier(.2,.7,.1,1)`, then the craft fades in over 120 ms. Under Reduce Motion it's static. It never plays
  at night.

## 7. Wordmark and lockup

`brand/flightday-lockup*.svg` sets the mark plus "Flight Day" in outlined Inter SemiBold on a 400 × 100 box. The
wordmark's baseline sits on the top edge of the horizon stroke (y 76.5), so the horizon also acts as the type's
ground line. Text starts at x 116, which leaves a gap of about two craft diameters after the mark.

Use the lockup on the HQ page, the site, the TV banner, the manual cover, Top Shelf and store art. Use the mark
alone on app icons, launch screens, favicons and complications. The wordmark is never used without the mark, except
as the app's display name, which is plain system text.

## 8. App icon

`brand/flightday-app-icon-1024.svg` is the master: 1024 × 1024, full bleed with no corner mask. It shows a deep
navy pre-dawn sky with a warm glow rising from the horizon and three faint stars. The sun is a gradient from Daybreak
to Ignition, sitting on a cream dawnline that runs edge to edge. Below it is the night-side ground. The ascent trail
brightens from 45 % to full white as it climbs toward a white craft with a soft halo.

The file has two named layers: **`#back`** (sky, glow, stars, ground, sun, horizon) and **`#front`** (trail and
craft).

| Platform | Derivation |
|---|---|
| iOS / iPadOS | Render the master at 1024. The system applies the mask. For the iOS 18+ appearance variants, Dark is the master itself and Tinted is the mono mark, white on black, at about 62 % of the canvas. |
| macOS | Render to the existing `mac-*` sizes. If the Mac build shows the icon unmasked, put the art on Apple's macOS rounded-rect template inset of about 10 %. |
| watchOS | Render the master as-is. The circle mask keeps the craft (furthest element) ≥ 55 px inside the edge. |
| tvOS | Layered image stack: **Back** = `#back` widened to 400 × 240 (800 × 480 @2x) and 1280 × 768. Sky and ground are horizontal bands, so they extend sideways while the sun and horizon stay centred. **Front** = `#front`, centred. Top Shelf (1920 × 720, 2320 × 720) = back layer plus the lockup at about 18 % height, left third. Top Shelf content stays dynamic where `ContentProvider` supplies it. |
| Android launcher (adaptive, 108 dp) | **Background** = sky, glow, ground and dawnline, full bleed, with the horizon moved to y ≈ 608/1024. **Foreground** = sun, trail and craft, scaled to 66 % about the canvas centre so everything sits in the 66 dp safe circle. (The master's craft sits 413 px off-centre and would be clipped unscaled.) **Monochrome** layer (Android 13 themed icons) = mono mark, same 66 % scale. |
| Android TV banner | 320 × 180 (`drawable-xhdpi/banner.png`) = Night background plus the lockup centred at about 70 % width. The banner must carry the name. |
| Launch screens (iOS, tvOS) | `LaunchBackground` = `#0A0E1A`; `LaunchMark` = `flightday-mark.svg` at about 96 pt. |
| Android splash | **Not branded.** The splash background is `#000000` with a transparent icon, because the bedroom TV cold-starts the app at night (§3.4). |



## 10. Files

| File | What |
|---|---|
| `brand/flightday-mark.svg` | Primary mark, for dark backgrounds (Moon + Ignition) |
| `brand/flightday-mark-on-light.svg` | Primary mark, for light backgrounds |
| `brand/flightday-mark-mono.svg` | One colour, `currentColor` (complications, themed icons, stamps) |
| `brand/flightday-lockup.svg` / `-on-light.svg` / `-mono.svg` | Mark plus outlined wordmark, 400 × 100 |
| `brand/flightday-app-icon-1024.svg` | App icon master, full bleed, with `#back` and `#front` layers |

All files are plain geometric SVG with no fonts and no external references, so builders can rasterise them with
any tool or port the coordinates in §6 into `scripts/make-icons.swift` and Android vector drawables.
