# Live wallpapers (binding build spec)

*Design lead, 14 November 2026. The maintainer approved this as a full build ("do whatever is best"). It is binding at ticket level:
Sol builders implement it directly, with no further approval round.*

*Depends on PARITY R2.21, the fixed Ambient clock (bug B), which ships first. Follows BRAND, THEME-LEXICON, the no-fake-data
rule and COORDINATION's load policy.*

## 0. Summary

Ambient gets a **Live wallpaper** background behind the fixed clock. It's built in this order:
1. **our own generative scenes:** Sky now, Starfield, Earth now and Weather now. They're licence-free, work offline and are
   cheap;
2. **curated public-domain video loops**, pre-encoded on StarkPC and served from our own host;
3. today's muted **Live stream**, which stays its own mode.

Every background carries an honesty credit ("Real footage …" or "Generated …"). Scenes and loops pause or step down on low
battery, Low Power Mode, thermal pressure and slow hardware. Bedroom screens show nothing at night. The clock never moves.

## 1. Setting (per screen)

Settings → This screen → Ambient → **Background**. Labels are literal (THEME-LEXICON rule 2).

| Option | What it shows | Today's value it replaces |
|---|---|---|
| **Still** | A photo from the existing feeds (APOD, launch images), or the owned sky gradient | `still` |
| **Animated** | The same photo with the existing slow zoom (107 %, 70 s loop) | `animated` |
| **Live wallpaper** | A generative scene or a video loop (§2, §3) | new |
| **Live stream** | The muted live launch webcast when a stream is live, else Live wallpaper (no blank screen) | `live` |

**Live wallpaper sub-settings:**
- **Source:** Automatic (default) · Scenes · Video loops.
  - Automatic uses scenes, and uses video loops only once a pack is downloaded and the tier allows it (§5).
- **Scene:** Automatic (default) · Sky now · Starfield · Earth now · Weather now.
- **Video pack** (when downloaded): Earth from orbit · Launches.
- **Pause on battery** (default on; Apple and tablets only): "Show a still picture when this device isn't charging".

**Prefs keys.** These are client prefs in `flightday/screen/prefs`, not part of the HA contract. Both apps use the same keys so
settings follow a screen:
```json
{ "ambient": { "mode": "still|animated|wallpaper|stream",
               "wallpaper": { "source": "auto|scenes|video", "scene": "auto|sky|stars|earth|weather", "pack": "earth|launches|null" },
               "pause_on_battery": true } }
```
- **Migration:** `live` becomes `stream`; `still` and `animated` stay as they are. Existing screens keep their current
  setting.
- **Defaults for new screens:**

| Screen | Default |
|---|---|
| iPad, Mac, Apple TV | Live wallpaper · Scenes · Automatic |
| iPhone | Still (Ambient there is on demand) |
| Panel | Animated (keeps the panel light). Live wallpaper is opt-in at the panel tier |
| Sony TV | Still. Live wallpaper is opt-in at the Sony tier |

## 2. Generative scenes (build first)

All four scenes are **deterministic** for a given time, location and data. That makes captures reproducible with `?now=` /
`-FDNow`. They use no network beyond the data the app already has. They're drawn in the theme's own palette, and Night uses
the night palette (§6). Each scene has **subtle continuous motion** (burn-in, §7) and an average luminance of at most 35 %
behind the clock zone, darkened by the existing scrim.

| Scene | What it is | Real inputs | Honesty credit |
|---|---|---|---|
| **Sky now** (the dawn sky) | A sky gradient and sun disc keyed to the **real solar elevation and azimuth** at home (NOAA solar position). Night below −18°, then astronomical, nautical and civil twilight, sunrise and day. Thin cloud wisps drift slowly | Home lat/lon from HA or the device; the device clock | `Generated · Sky now, sun from your location` |
| **Starfield** | Stars down to magnitude 5.0 (about 1,600) from the **HYG database v4.x** (CC BY-SA 4.0; compiled from Hipparcos, Yale BSC and Gliese), projected for home and local sidereal time, turning at the real 15° per hour, tinted by colour index. A faint **procedural** Milky Way band (our own art), and the Moon at its computed position and phase (our own code, standard formulas) | Location, time, the bundled HYG subset | `Generated · Tonight's sky, HYG star data (CC BY-SA 4.0)` |
| **Earth now** (slow globe and ISS track) | The existing globe with the real day/night terminator and slow rotation. The **ISS position and ground track** come from data the app already has (the hub, else wheretheiss.at); without it, the globe only | Time; ISS data with its "as of" time | `Generated · Earth now, ISS from {source} as of {time}` |
| **Weather now** (weather-reactive clouds and rain) | Procedural cloud cover and density from the current condition and cloud cover. **Rain or snow particles only when the real current or nowcast data says so.** Stale data (past the existing freshness rules) means a calm neutral sky plus "as of" | The `weather` role order, Open-Meteo or nowcast | `Generated · Weather now, {source} as of {time}` |

**Automatic scene:**
- Starfield from civil dusk to civil dawn.
- Sky now within ±60 min of sunrise and sunset.
- Weather now when it's raining, snowing or overcast (≥ 80 % cloud), with fresh data.
- Otherwise Sky now.
- Earth now is offered only on tiers that allow it (§5), and Automatic never picks it.

**Implementation:**
- **Web/Android:** Canvas 2D for Sky now, Starfield and Weather now; WebGL for Earth now (the existing globe code). A shared
  render loop that respects the §5 caps.
- **Apple:** SwiftUI `TimelineView` + `Canvas`, or SpriteKit, for the 2D scenes; the existing globe (SceneKit or RealityKit)
  for Earth now.
- **Rule:** visual parity, not pixel parity (PARITY).

**Assets bundled with the apps (the total stays under 1 MB):**
- the star data subset `stars-hyg-v4-mag5.json` (about 40 KB). It's a **separately licensed data file**, see below;
- one 1920 × 1080 WebP poster per scene, for widgets and fallbacks (§9);
- the scene code.

**Star data licence** (amended 14 Nov; the Yale catalogue was wrongly called public domain, which FE-A15 caught):
- **Source:** the HYG database v4.x, from its maintainer's official repository (astronexus). PROVENANCE records the exact URL,
  version and commit, the fetch date, the original's SHA-256, the subset rule (magnitude ≤ 5.0; fields: id, RA, Dec, mag,
  colour index, proper name, Bayer id) and the output SHA-256.
- **Licence: CC BY-SA 4.0**, for the data file only. The app code stays Apache-2.0.
  - **Attribution:** in the credit line (§11), in NOTICE ("Star data: HYG database by David Nash (astronexus), CC BY-SA 4.0,
    adapted: subset to magnitude 5.0"), and in Settings → About → Acknowledgements.
  - **Share-alike:** the bundled subset is an adaptation. We publish it, with `LICENSE-DATA` (CC BY-SA 4.0) and its generation
    script, in the public repo, under the same licence.
  - **Technical restrictions:** CC 4.0 forbids restrictive technical measures on the licensed material. Our answer is that the
    identical file is freely available unrestricted from the public repo (parallel distribution), whatever store packaging
    applies to the app.
- **The license checker and privacy-guard accept `CC-BY-SA-4.0` for data files** listed in NOTICE, and nowhere in code.
- **Fallback:** if HYG verification fails, ship a generated star field with plausible, unreal positions, credited `Generated ·
  Star field (not the real sky)`. Never call it tonight's sky.
- **Yale BSC is not used directly.** NASA HEASARC's licensing note says Yale and the authors may keep copyright.

## 3. Video loops (build second)

### 3.1 Content and licences

**Pack "Earth from orbit"** (6–8 clips):
- ISS Earth-view time-lapses and real-time views. **Public domain, NASA-created**: NASA Image and Video Library, the JSC Crew
  Earth Observations.
- **Avoid:** identifiable people, NASA insignia dominating the frame, and on-screen text or watermarks (crop them out).

**Pack "Launches"** (4–6 clips):
- NASA launches, for example SLS/Artemis I and Shuttle archive footage. Public domain, NASA-created.
- **No commercial providers' footage** unless that specific clip is explicitly public domain or CC0, recorded in PROVENANCE.

**ESA footage** is allowed only when the clip is marked **CC BY-SA 3.0 IGO**. Our edited loop then carries the same licence,
with attribution in the credit and in PROVENANCE.

**Not in ads** (BRAND §5 amendment): a frame showing a real agency's logo or vehicle can't be used in ads or motion pieces.
In-app use with credit is fine.

**Every clip has a PROVENANCE entry**, following the `web/img/PROVENANCE.md` pattern:
- exact source URL and catalogue id;
- creator and credit;
- licence terms and the date they were checked;
- fetch time (UTC);
- the original's size and SHA-256;
- every processing step (trim, crop, seam crossfade, encode parameters);
- each output's size and SHA-256;
- the NOTICE credit line;
- a no-endorsement note.

It goes in `media/packs/<pack>/PROVENANCE.md` in the public repo, and in the pack manifest.

### 3.2 Encoding (StarkPC only, via the job wrapper; never on the MacBook)

- **Loops** (the lead's decision, 14 Nov): **24–30 s** each, seamless, with a 1 s crossfade at the loop point. When a
  budget is tight, lower the bitrate rather than shorten the loop. No audio track. SDR, 8-bit, BT.709. Frame rate
  is the source's native rate, capped at **30 fps**.
- **Variants per clip:**

| Variant | AV1 | HEVC | H.264 | Who uses it |
|---|---|---|---|---|
| 2160p30 | — | about 6–8 Mbps: the lowest bitrate reaching **VMAF ≥ 93**, and **≤ 25 MiB per file**, so ≤ 6.9 Mbps at 30 s. If that can't be met, **drop the 2160p variant** for that clip | — | Apple TV, optional "4K" setting |
| 1080p30 | ≤ 3 Mbps | ≤ 4 Mbps | ≤ 6 Mbps | iPad, Mac, Apple TV, Sony TV, iPhone |
| 720p30 | ≤ 1.5 Mbps | ≤ 2 Mbps | ≤ 3 Mbps | Panel tier; iPhone on cellular |
| Poster | WebP 1920 and 720 (the first frame) | | | Still fallback, widgets, Top Shelf |

- **Budget:**
  - **Every file ≤ 25 MiB.** That fits Pages-class limits and keeps downloads small.
  - **≤ 100 MB per pack** at 1080p HEVC, and **≤ 50 MB** at 720p.
  - When a clip doesn't fit, lower its bitrate within the table's caps (a VMAF floor of 93 at 2160p), then drop the 2160p
    variant. Never raise bitrates.
- **Earth from orbit quality bar** (the lead's decision, 15 Nov 2026):
  - **Why:** VMAF 93 isn't meaningful for this grainy orbital source. The NASA 4K Earth Views top out around VMAF
    84–92 at 1080p on every encoder.
  - **The bar for Earth clips:** **VMAF ≥ 86 at 1080p and 720p**, plus a visual check that there's no banding or
    blocking. No Earth clip reaches 93 at 2160p, so the Earth pack ships without 2160p variants, and Apple TV plays
    Earth at 1080p.
  - **Clips:** `earth-desert-coast` (VMAF 84–88) is dropped. Earth ships with 6 clips (within the 6–8 range).
  - **Launches and every other pack** keep the table above, including VMAF ≥ 93 at 2160p.
  - **Per-variant scores:** `oss/reports/2026-11-15-fe-l5-delivery.md`.

### 3.3 Hosting (Website & launch owns it; never hotlink NASA or ESA)

- **Where:** the custom domain **`media.flightday.app`**, so the URLs and clients are the same whatever sits behind it.
  - **Recommended:** a Cloudflare **R2** bucket `flightday-media`. It's likely $0 at our volume but needs a card on file.
  - **Alternative:** Cloudflare Pages Free. Every file is ≤ 25 MiB, so it fits technically, but only if Cloudflare's terms
    allow serving video from it. Their CDN terms point video at paid services.
  - **The lead decides.** Clients don't change either way.
- **Keys** are immutable and versioned: `packs/v1/<pack>/<pack-version>/<clip>-<height>.<codec>.mp4`, plus
  `packs/v1/<pack>/<pack-version>/manifest.json` and `packs/v1/index.json`.
  The canonical discovery URL is **`https://media.flightday.app/packs/v1/index.json`**. There is no root
  `/index.json` alias; the discovery index is the only mutable key, updated by expected-hash compare-and-swap.
  Per-pack manifests remain immutable under their versioned paths.
- **Headers:**
  - media: `Cache-Control: public, max-age=31536000, immutable`;
  - manifests: `max-age=3600`;
  - no cookies.
  - CORS allows `GET`/`HEAD` from exactly `https://flightday.app` and
    `https://appassets.androidplatform.net` (Android WebViewAssetLoader). The lead dropped `null` on 15 Nov 2026;
    it receives no ACAO. Apple clients are native, so CORS does not apply to them.
- **Privacy:** no account and no identifiers. `/privacy` gains one line: "Wallpaper video packs download from
  media.flightday.app; requests carry no account or device id."
- **The house mirror (optional):** when a hub is configured, clients fetch packs through hub `/media/packs/…`. The hub fetches
  once for the whole house (FE-B8).
- **Manifest** (`manifest.json`):
  `{pack, version, title, licence_summary, clips: [{id, title, credit, licence, source_url, duration_s, poster: {…}, variants: [{codec, height, fps, kbps, bytes, sha256, url}]}]}`.
  **Published URL contract:** variant and poster `url` fields, `provenance_url`, and index `manifest` fields are
  absolute HTTPS URLs on `media.flightday.app`. FE-L5 delivery manifests use relative local paths as staging input;
  the uploader rewrites these to absolute immutable object URLs before publication. Attribution `source_url` fields
  identify the original source and are never playback URLs. Clients verify every file's SHA-256 before use.

### 3.4 Playback

| Platform | Player | Codec choice (first that's hardware-decoded) |
|---|---|---|
| iPad, iPhone | `AVQueuePlayer` + `AVPlayerLooper`, muted, `allowsExternalPlayback = false`, background audio session not used | AV1 if `VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)`, else HEVC, else H.264 |
| Mac | Same, plus pause while the window is occluded (`NSWindow.occlusionState`) | Same |
| Apple TV | Same. The 4K variant only with Settings → "4K video loops" (default off) | Same |
| Panel, Sony TV (WebView) | `<video muted loop playsinline preload="auto">` with an explicit loop point; the native bridge reports thermal state | `navigator.mediaCapabilities.decodingInfo` with `powerEfficient: true`: AV1, then HEVC, then H.264 |

### 3.5 Cache and updates

- **Download** happens only when a pack is enabled: Settings → Storage → **Video loops**, a list with sizes and Download /
  Remove. Downloads are on Wi-Fi only by default (iPhone, iPad), resumable, and verified by SHA-256.
- **Where:** the platform caches directory, which the system may purge. A purged pack is re-downloaded on next use.

| Device | Cache cap |
|---|---|
| iPhone | 200 MB |
| iPad, Mac, Apple TV | 400 MB |
| Panel | 200 MB |
| Sony TV | 150 MB |

  Over the cap, the least recently used variant goes first.
- **Updates:** check `/packs/v1/index.json` at most every 24 h, when idle and on Wi-Fi. Download new pack versions in the background,
  switch over after verification, and delete the old version.
- **Background on TVs:** downloads on in-use TVs happen in the background, with nothing visible or audible (the TV
  background-install rule).
- **App bundles contain no video.**

## 4. Live stream (unchanged)

Today's muted live webcast behind the clock (wallhub's stream pick, or the featured launch's live webcast). The existing scrim
and privacy rules apply ("YouTube · Bedroom" only). When no stream is live it falls back to **Live wallpaper**, never to a
blank screen. The 34 ms frame-time fallback is unchanged.

## 5. Tiers and caps

| Tier | Devices | Scenes | Video | Render scale | Frame cap |
|---|---|---|---|---|---|
| **Panel tier** | The wall panel and Android tablets | Sky now, Starfield, Weather now; Earth now only on the "lighter tier" globe | 720p H.264 or HEVC, ≤ 2 Mbps | 0.5× canvas, upscaled | **20 fps** scenes, 30 fps video |
| **Sony tier** | Sony / Google TV WebView | 2D scenes only (Sky now, Starfield, Weather now) | 1080p HEVC or AV1, ≤ 4 Mbps (hardware decode) | 0.5× | **15 fps** scenes, 30 fps video |
| **Apple tier** | iPad, Mac, Apple TV | All four | 1080p (Apple TV 4K optional) | 1× | 30 fps |
| **Phone tier** | iPhone | All four, while Ambient is open | 1080p on Wi-Fi, 720p on cellular | 1× | 30 fps; 15 fps unplugged |
| **Static** | Watch, widgets, Top Shelf, Live Activities | — | — | — | Poster images only (§9) |

**Frame-time guard** (web/Android, which extends the existing rule):
- p95 frame time above 34 ms for 10 s steps down one level: scene 30 fps, then 15 fps, then Animated, then Still.
- Recovery waits 10 minutes of good frames. Each step is logged.

## 6. Night

1. **Bedroom-area screens and the bedroom TV show no wallpaper at night.** "At night" means `sleep_mode` is on, or the Night
   area or night overlay is showing. The screen is true black or backlight off, exactly as today. The alarm scene (T−10) is
   the only thing that animates there.
2. **Other screens get the dimmed night version** while sleep mode is on, or between this night's bedtime target and the next
   wake:
   - **Starfield** in the night palette (red and amber on black, PARITY §2.2), ≤ 15 % peak luminance, ≤ 10 fps, very slow
     drift;
   - video loops pause and the poster dims to 10 %;
   - Live stream falls back to the night Starfield.

   This is a **display style keyed to the schedule**, like the existing night look. It starts no Goodnight, sound, lights or
   sleep mode, so bedtime stays a target only.
3. At wake, or when Night is left, the scene crossfades back over 900 ms (the shared motion token). Under Reduce Motion it
   cuts.

## 7. Burn-in and the clock

- **PARITY R2.21 is binding.** The clock has one fixed position and size, and every static element, the credit line included,
  drifts by at most 3 px. Backgrounds never push or resize the clock.
- **Backgrounds supply the motion.** Scenes always have continuous subtle motion. Loops are moving footage by nature. Still and
  Animated keep the existing slow zoom.
- **OLED caution** (iPhone, OLED TVs): scenes never hold a bright static region for more than 60 s, and the average luminance
  stays ≤ 35 % behind the text zone.

## 8. Pausing and stepping down (power and thermal)

The fallback, in order, is **Still poster** (the wallpaper's own poster), then the photo feed, then the sky gradient. A
pause crossfades to the poster over 900 ms. A resume waits for the condition to clear, plus **2 minutes**, to avoid flapping.

| Condition | Action |
|---|---|
| Low Power Mode (iOS/iPadOS/macOS), or Android power saver | **Still poster** |
| Unplugged and battery < 30 % (resume at ≥ 35 %) | **Still poster** |
| Unplugged with Pause on battery on (default) | Still poster after **30 min** of continuous Ambient |
| Thermal state `fair` (Apple), or `MODERATE` (Android, through the bridge) | Scenes at 15 fps; video unchanged |
| Thermal `serious` / `critical` (Apple), or `SEVERE` and above (Android) | **Still poster** |
| Reduce Motion, or `prefers-reduced-motion` | **Still** (accessibility) |
| App in the background, window occluded, page hidden | Pause, holding no decoder |
| Frame-time guard (§5) | Step down one level |

## 9. Widgets, Watch, Top Shelf

- **Widgets:** static. They use the poster for the chosen scene or clip. Sky now gets a pre-rendered poster per timeline
  entry, hourly at most. Never video.
- **Watch:** no wallpapers. Complications are unchanged.
- **Top Shelf:** the current pack's poster, or the scene poster. It stays dynamic where `ContentProvider` already supplies
  content.

## 10. Demo house

- **The default is Live wallpaper, Scenes, Automatic,** with `now` from the scenario. For example, the `night` scenario shows
  the night Starfield on non-bedroom screens and black on Bedroom iPad, and `rain-soon` shows Weather now with rain only after
  the scenario's onset.
- **No video downloads in the demo.** If a pack is already on the device, the demo may use it.
- **ISS data** comes from the space snapshot in `snapshot` mode, and live otherwise.
- **Credits** show as usual. Weather credits read "Sample data", because the demo's weather is sample data.
- **Fixture:** `fixtures/demo-house/manifest.json` gains `"ambient_default": {"mode": "wallpaper", "source": "scenes",
  "scene": "auto"}` (FE-W16 adds it).

## 11. Honesty labels (the credit line slot)

| Background | Credit line | a11y label |
|---|---|---|
| Video loop | `Real footage · {clip title} · {credit}`, for example "Real footage · Earth from the ISS · NASA" | "Background: real footage, {clip title}" |
| Scene | `Generated · {scene credit}` (§2). Starfield: `Generated · Tonight's sky, HYG star data (CC BY-SA 4.0)` | "Background: generated scene, {scene name}" |
| Live stream | Unchanged: "LIVE · {title}" and the privacy rules | Unchanged |
| Photo | Unchanged (picture credit) | Unchanged |

A credit is never hidden while the background is visible. On dim night screens it's dimmed with the scene. Generated scenes
never show weather, rain or the ISS without real data behind them (no fake data).

## 12. Tickets (binding; each ships with a CHANGELOG entry to the house TestFlight track and the house APK)

| ID | Ticket | Owner · machine | Needs | Done when |
|---|---|---|---|---|
| **R2.21** | The fixed Ambient clock (bug B) | Apps (in progress) · OMA / MBP | — | The PARITY R2.21 capture test passes on every platform |
| **FE-W16** | **Scenes, web/Android:**<br>• the Background setting, prefs and migration (§1)<br>• the four scenes (§2) and the Automatic choice<br>• the panel and Sony tiers and the frame-time guard (§5)<br>• night (§6), burn-in (§7), pause rules through the native thermal bridge (§8)<br>• credits (§11) and demo defaults (§10) | Sol builder · OMA (gate) | R2.21 | §13 tests 1–4, 6, 7 pass on panel and TV viewports |
| **FE-A15** | **Scenes, Apple:** iPad, iPhone, Mac, Apple TV. The same scope as FE-W16, plus Low Power Mode, battery, thermal and occlusion (§8), and static widget and Top Shelf posters (§9) | Sol builder · MBP (one heavy job) | R2.21 | §13 tests 1–4, 6, 7 pass on simulators. Battery test on a real iPad when available |
| **FE-L5** | **Curate and encode packs:** Earth from orbit and Launches (§3.1–3.2), PROVENANCE per clip, variants, posters, manifests | Website & launch · **StarkPC** (job wrapper, VALORANT check) | — | Every clip within budget; PROVENANCE complete; privacy-guard clean |
| **FE-S12** | **Hosting:** R2 bucket, `media.flightday.app`, headers and CORS, an upload and manifest publish script, the `/privacy` line | Website & launch · MBP (light) | FE-L5 | Manifests resolve; SHA-256 values verify; CORS denies other origins |
| **FE-W17** | **Video loops, web/Android:** codec choice, download, cache and update (§3.4–3.5), playback at the panel and Sony tiers, hub mirror client | Sol builder · OMA (gate) | FE-W16, FE-S12 | §13 tests 2, 3, 5, 6, 8 pass |
| **FE-A16** | **Video loops, Apple:** `AVPlayerLooper`, codec choice, background `URLSession` downloads, cache and update, the 4K option on Apple TV | Sol builder · MBP | FE-A15, FE-S12 | §13 tests 2, 3, 5, 6, 8 pass |
| **FE-B8** | Hub media mirror (optional): `/media/packs/…` cache-through with SHA-256 verify | Home brain · OMA | FE-S12 | Clients prefer the hub when it's configured; works offline after the first fetch |

**Order:**
1. R2.21.
2. FE-W16 and FE-A15 in parallel, with FE-L5 and FE-S12 in parallel alongside them.
3. FE-W17 and FE-A16.
4. FE-B8 whenever it's ready.

Each part ships on its own.

## 13. Acceptance tests (per platform)

1. **The clock doesn't move.** The R2.21 script runs over captures in every Background mode, at 06:00, 12:00, 18:00 and
   T−30 of a launch. The clock's bounding box must be identical within 3 px.
2. **Pause rules.** Simulate each §8 condition:
   - Apple: Low Power Mode, battery levels, thermal state through test hooks;
   - Android: thermal status injected through the bridge, slow frames injected.

   The still poster must appear within 2 s, and playback must resume only after clear + 2 min.
3. **Night.** A bedroom screen with sleep mode on renders **no wallpaper frames** (zero animation callbacks, player paused, a
   black capture). A non-bedroom screen at night shows the night Starfield at ≤ 15 % peak luminance and ≤ 10 fps, measured.
4. **Power budget.**
   - iPad unplugged, 60 min against a Still baseline: Scenes add ≤ 5 % battery; video adds ≤ 6 %.
   - Panel: average CPU ≤ 25 % and frame p95 ≤ 34 ms at the panel tier over 30 min.
   - Sony: no frame-guard step-down in 10 min of 2D scenes.
5. **Licences.**
   - Every clip has a PROVENANCE entry, and its SHA-256 matches the manifest.
   - The credit line equals the manifest credit.
   - No hotlinked URLs, so every media URL is on `media.flightday.app` or the hub.
6. **Fallbacks.** Offline with no pack gives scenes. A scene error gives the poster, then the photo, then the gradient. No
   error UI, and no blank frame longer than 1 s.
7. **Demo.** Captures are deterministic with `?now=` / `-FDNow` for each scenario. There are no network calls except space
   data in live mode.
8. **Size.** App bundle growth is ≤ 1 MB. Cache caps hold, LRU eviction works, and resumed downloads verify.
