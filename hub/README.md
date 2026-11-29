# Flight Day Hub (wallhub)

## Apple next-hour rain

`GET /v1/weather/nowcast` is public, like `/v1/headlines` and `/v1/background/now`.
It returns `{source:"apple", as_of, summary, minutes:[{t,intensity_mm_h,chance}], attribution_url}`.
All timestamps, including those inside `summary`, are ISO UTC; clients format them in their
local 12h/24h style. `chance` is 0–1 and intensities are mm/hour. Up to 60 contiguous minute
intervals are returned, starting with the interval covering now; elapsed cached minutes are
removed. Dry forecasts have `summary:null`. Missing/unsupported/invalid data, errors, expired
cache, or missing home produce HTTP 200 `{source:"apple",summary:null,unavailable:true}`.
Clients should prefer this endpoint and fall back to Open-Meteo `minutely_15` on unavailable
or transport failure; a valid dry Apple forecast needs no fallback.

The poller uses the existing home location (explicit `[home]` override, otherwise HA home
configuration), requests only `forecastNextHour`, and caches for five minutes. Requests to the
hub never trigger Apple requests. A durable attempt reservation preserves the five-minute
floor across restarts; HTTP Retry-After can extend it. One hub uses at most about 8,928 Apple
requests per 31-day month, well below 500,000. Location changes hide the previous forecast.
Rates are divided by four to apply the shared 15-minute bands: wet ≥0.1 mm, light <1 mm,
moderate 1–4 mm, heavy >4 mm. Unknown gaps never imply a rain ending.

WebSocket `/v1/stream` includes `snapshot.data.weather_nowcast`; subsequent
`{topic:"weather_nowcast",data:<same response>}` messages report summary/availability changes.
Clients may GET every five minutes for fresh minutes even when the summary stays unchanged.

Compose mounts `deploy/secrets/weatherkit.p8` as `/run/secrets/weatherkit_key`, selected by
`WEATHERKIT_KEY_FILE`. Provision it for container uid 65532, mode 600; keep it out of Git and
the build context. JWTs use ES256 and the configured `[weatherkit]` identifiers, Apple's required header `id`, and one-hour expiry.

**Apple Weather attribution required:** show the official **Apple Weather** mark and link to
the returned `attribution_url` whenever Apple data is shown. This includes charts and dry
forecasts. Follow [Apple's attribution guidance](https://developer.apple.com/weatherkit/)
and [legal attribution](https://weatherkit.apple.com/legal-attribution.html).

`wallhub` is a shared, cached space-data service and background director for Flight Day screens. `flightday-usage` summarizes local Claude Code and Codex CLI logs without sending conversation content. MIT OR Apache-2.0.

```mermaid
flowchart LR
  Public[Space APIs] --> Cache[wallhub disk cache]
  HA[Home Assistant calendars / weather / sun] --> Director[Shared director]
  Cache --> Director
  Prefs[Stored mission preferences] --> Director
  Logs[Local AI logs] --> Collector[flightday-usage allowlisted summary]
  Collector -->|Authenticated POST| Hub[wallhub]
  Cache --> Hub
  Director --> Hub
  Hub -->|REST + WebSocket| Screens[Panel / TVs / Apple clients]
```

## Build and run

Rust 1.95 or newer; no external native TLS library needed. Binaries are native to the build OS (macOS, Linux, Windows). They are not guaranteed fully static; Linux musl cross-builds are optional and unverified here.

```sh
cargo build --locked --release --bins
cp wallhub.example.toml wallhub.toml
./target/release/wallhub --config wallhub.toml
./target/release/flightday-usage --dry-run --host example-host
```

By default Flight Day Hub binds to loopback, uses `data/`, UTC and the production Launch Library API. A durable rolling-hour budget allows at most 15 requests across all LL feeds; failures retain cache and back off, honoring Retry-After. Configuration: TOML plus overrides `WALLHUB_CONFIG`, `WALLHUB_BIND`, `WALLHUB_DATA_DIR`, `WALLHUB_LL_BASE`, `WALLHUB_TIMEZONE`, `WALLHUB_HA_URL`, `WALLHUB_COLLECTOR_TOKENS_FILE`. Set an IANA timezone; do not depend on the container's local timezone. See `.env.example` (not automatically loaded).

Secrets are environment variables or files: `NASA_API_KEY[_FILE]` (default DEMO_KEY), `HA_TOKEN[_FILE]`, `WALLHUB_PREFS_TOKEN[_FILE]`. The collector-token file is a private JSON object mapping each host to its unique random token, minimum 32 characters. `WALLHUB_PREFS_TOKEN` is a separate minimum-32-character token for screen preference edits; if unset, the executable generates a private `prefs-token` file in the data directory and reuses it after restart. Generate values with `openssl rand -hex 32`; never put actual values in committed config. Restart to rotate tokens.

## API and client integration

| Route | Contract |
|---|---|
| GET `/healthz` | Process liveness, not upstream readiness |
| GET `/v1/launches`, `/v1/previous` | Upcoming/previous LL launch payloads, including webcast URLs |
| GET `/v1/events`, `/v1/astronauts`, `/v1/programs` | LL payloads |
| GET `/v1/missions` | Object with independent `events`, `astronauts`, `programs` cache envelopes |
| GET `/v1/iss`, `/v1/news` | ISS position / Spaceflight News payloads |
| GET `/v1/apod`, `/v1/images` | NASA APOD (validated; see below) / Image Library payloads |
| GET `/v1/headlines` | General top stories: `data.items[]` `{id,title,source,published_at,url,summary?}` (≤`max_items`, newest first) and `data.sources[]` per-feed status |
| GET `/v1/ai/news` | AI headlines, same envelope and item shape as `/v1/headlines` (≤20, 30 min cache); see "AI news and daily brief" |
| GET `/v1/ai/brief` | Latest daily AI brief `{generated_at,received_at,model,tool,posted_by,bullets[{text,source_title,url}],item_ids[],stale}`; 404 before the first one |
| POST `/v1/ai/brief` | Store a brief (collector bearer token); 422 unless every bullet cites a URL in the current `/v1/ai/news` cache |
| GET `/v1/background/now` | Shared selected item, credit, reason, timestamps, daypart, scrim, optional cached image URL and the shared Ambient live `stream` (see below) |
| GET `/v1/launches/featured` | `selected` `{id,kind,data}`, reason, secondary missions and source freshness |
| GET, PUT, PATCH `/v1/prefs` | Shared persisted preferences and per-screen settings; GET is open, PUT/PATCH require preferences bearer token |
| GET `/v1/sleep`; PUT, DELETE `/v1/sleep/{personId}` | Opt-in household sleep summaries; **every route, GET included, requires the preferences bearer token** (see below) |
| GET, POST `/v1/usage`, `/usage.json` | Merged usage / upload one host report with that host's bearer token |
| GET `/v1/t3` | Host-scoped T3 activity, recent agents and linked PRs |
| GET `/v1/iss/overhead` | Current geometric ISS elevation, or `available:false` |
| GET `/v1/stream` | WebSocket snapshot, then `{topic,data}` updates. Optional `?token=<preferences token>` (or a bearer `Authorization` header) adds the private `sleep` topic; a wrong token is 401 |
| GET `/openapi.json`, `/usage.schema.json` | Generated OpenAPI 3.1 and copied dashboard usage contract |
| GET `/media/<hash>.<ext>` | Cached still image |

Space endpoints return `{data,fetched_at,next_attempt,error,ttl_seconds,stale}`. `data` retains the upstream JSON structure. Status 503 means no usable cache yet; a last-known value returns 200 with `stale:true`. Client adapters must unwrap `.data`, inspect freshness, and map LL fields as in the existing dashboard. `/v1/missions` has three such envelopes; each can independently be absent/unavailable. No silent fake space data is supplied.

WebSocket topics: `snapshot`, source names, `background`, `usage`, `prefs`, `featured`, `t3`, `agent_started`, `agent_finished`, `iss_overhead`, and `sleep` (authorized streams only). The snapshot includes sources, preferences, featured mission, background and usage. `resync` means a slow consumer missed updates: re-fetch REST or reconnect. Reconnect with backoff. Screens should subscribe to the server scene instead of independently drawing random backgrounds. Client rendering still owns crossfades, countdown interpolation, scrims, iframe/video playback and reduced motion. This service does not edit or install those clients.

### Tracked mission preferences (v1.6.1)

PUT replaces the complete preferences document (omitted fields reset to defaults):

```json
{
  "pinned_mission_id": "launch:LAUNCH-LIBRARY-ID",
  "pin_expires_at": null,
  "priorities": ["spacex+nasa", "blue-origin+amazon", "usa", "others"],
  "hidden_providers": []
}
```

Use `event:123` for an event. Missing expiry defaults to scheduled time + six hours, or 24 hours when the item is absent, capped at 30 days. Terminal launch status or elapsed end time auto-unpins. Explicit deadlines cannot exceed 30 days. A missing/offline feed does not itself unpin; `pin_pending:true` makes the unavailable pin visible. Hide filters take precedence over pins. To unpin, send `pinned_mission_id:null`.

Selection order: visible pin, provider-confirmed live webcast, preference rank, descending significance for US-tier launches, earliest scheduled time, then ID. The launch window continues to govern background timing. The default priority groups are **SpaceX + NASA**, **Blue Origin + Amazon/Kuiper**, **other USA**, then **everyone else**. Within each US group, significance precedes time; everyone else uses time. A mission associated with NASA joins the top group even when another agency supplies the launcher. A SpaceX launch carrying Kuiper remains in the top SpaceX group. US affiliation uses provider/mission-agency country metadata, US pad country, or recognized US provider names; unknown affiliation remains in the final tier.

Saved preferences remain authoritative, including previously saved v1.6 arrays. To adopt the new defaults on an existing installation, PUT the new priority array while retaining the desired pin and hide fields. Reorder the new named groups or supply custom match strings. Custom strings match case-insensitively against provider, vehicle and mission names; colon-separated terms must all match. Legacy `spacex:starship` and `nasa:artemis` rules remain supported. `others` is a catch-all. Hidden providers match case-insensitive substrings of provider name/abbreviation and take precedence over pins. The first eight remaining candidates are secondary chips. Selection is limited to fetched pages.

Each launch in `/v1/launches`, `/v1/previous`, featured/secondary entries, and WebSocket source data includes `priority_tier` (1–4), `significance_score`, and `significance_reason`. These annotations do not modify the stored upstream payload or reorder the upstream launch list. The score is a deterministic metadata heuristic, not measured popularity:

| Score | Reason |
|---|---|
| 80 | Crewed metadata, launch crew, or explicit crewed/Crew-N mission name |
| 70 | Starship flight |
| 60 | Artemis or identified NASA science flagship |
| 50 | Maiden/inaugural/first flight or explicit new-vehicle metadata/name |
| 40 | Falcon Heavy or New Glenn, excluding routine constellation batches |
| 30 | Cape Canaveral/Kennedy pad within 1,000 km of configured home |
| 20 | Webcast URL available |
| 10 | Routine or unspecified mission |
| 0 | Routine Starlink/Kuiper batch |

The first matching significant category wins. Crewed, Starship, flagship and maiden evidence can elevate a constellation mission; webcast, heavy vehicle and Cape location do not elevate a routine batch. The Cape score needs valid home and pad coordinates. It is a proximity heuristic, not confirmed visibility: trajectory, weather and lighting are not modelled. No home coordinates are exposed. Unknown metadata gets conservative defaults; the reason explains the selected category.

Changes persist before acknowledgement and immediately broadcast `prefs` and `featured`; background follows within the five-second director tick (plus image-fetch latency). Expiry broadcasts the same updates. No screen should infer LIVE from a countdown reaching zero.

### Screen settings and global preferences

`/v1/prefs` also carries `screens` (always an object, possibly empty) and `global`. Keys inside both are camelCase, matching the Apple clients; the original top-level fields stay snake_case.

```json
{
  "screens": {
    "<device-id>": {
      "name": "Bedroom TV",
      "areas": ["home", "space", "night"],
      "homeTiles": ["launch", "weather", "limits"],
      "nightLook": "black",
      "ambient": "animated",
      "brightness": 80,
      "nightBehavior": "dim",
      "nightBrightness": 10,
      "theme": "tokyo-night"
    }
  },
  "global": {
    "alarmMaxVolume": 35,
    "launchPriorityTweaks": { "boost": ["rocket lab"], "demote": ["spacex:starlink"] }
  }
}
```

- Every screen field is optional (absent = client default). Device ids: 1–128 of `A-Z a-z 0-9 - _ . :`; at most 64 screens. `name` 1–64 printable characters. `areas` (≤16) and `homeTiles` (≤32) are ordered, unique ids of 1–32 `a-z 0-9 - _`; Home tiles not listed are hidden. `theme` is an id of the same form (≤40). Area/tile/theme ids are not an enum, so clients can add tiles without a hub release.
- Enums: `nightLook` `black | clock` (`pure_black` / `night_clock` accepted as input and stored canonically), `ambient` `still | animated | live`, `nightBehavior` `dim | off | stay_on`. `brightness`, `nightBrightness`, `alarmMaxVolume` are percent 0–100. `alarmMaxVolume` is a mirror; the Home Assistant helper stays authoritative.
- `launchPriorityTweaks` rules use the custom-priority match syntax (≤32 each, 1–100 characters). Boosted launches sort ahead of every priority group, demoted ones after; pin and live webcast still lead.
- Writes: body limit 64 KiB (413). Auth is checked before the body is parsed (401). Malformed JSON is 400. Unknown keys, bad enums and out-of-range values are 422 `{"error":"invalid_prefs","detail":"screens.tv.volume: unknown field `volume`, expected one of …"}`; the detail names the field path. Rejected writes change nothing.
- `PUT` replaces the document, except an omitted `screens` or `global` keeps the stored value so older full-document clients do not erase screen settings (send `{}` to clear). `PATCH` is an RFC 7396 merge patch (`application/merge-patch+json` or `application/json`): objects merge, `null` deletes a screen or field, then the merged document is validated like PUT. Example: `{"screens":{"sony-tv":{"nightLook":"clock","ambient":null}}}`.
- Persistence is write-temp, fsync, rename before acknowledgement. Existing `prefs.json` files without the new fields load unchanged. A write that changes the document broadcasts `prefs` (full document) and `featured` on `/v1/stream`; a no-op write broadcasts nothing.

## Sleep summaries (personal health data)

Each person opts in on their own phone; only a summary is sent, never samples. Shape (camelCase, times RFC 3339 UTC truncated to whole seconds):

```json
{"id":"<personId>","name":"Example","source":"apple-watch","updatedAt":"2026-11-14T12:00:00Z","nights":6,"averageAsleepMinutes":418,
 "lastNight":{"bed":"2026-11-14T03:00:00Z","wake":"2026-11-14T11:00:00Z","asleepMinutes":431,"inBedMinutes":468,"awakeMinutes":22,"remMinutes":96,"coreMinutes":262,"deepMinutes":73}}
```

- `PUT /v1/sleep/{personId}` creates or replaces → 200 with the stored object. `DELETE /v1/sleep/{personId}` ("stop sharing") removes the person entirely → 204, also when absent. `GET /v1/sleep` → `{"people":[…]}` sorted by id.
- **Auth**: every route needs `Authorization: Bearer <preferences token>` (401 otherwise, also when no token is configured). On `/v1/stream` the snapshot carries `sleep` (`{"people":[…]}`) and `sleep` updates are sent only when the socket was opened with `?token=` or the bearer header; other sockets never see them.
- **Validation** (422 `{"error":"invalid_sleep","detail":"<field>: …"}` unless noted): `personId` is a lowercase slug of 1–32 `a-z 0-9 - _` **or** a lowercase hyphenated UUID, which is what the Apple app generates (400 otherwise). `id` must equal it. `name` 1–64 printable characters. `source` is `apple-watch | iphone | home-assistant`. `updatedAt` no more than 10 min ahead and under 48 h old. `nights` integer 0–31. Minutes are integers 0–1440 and stages total ≤1440. `wake` comes after `bed`, at most 24 h later, not in the future, within 9 days. `averageAsleepMinutes`, `lastNight`, `awakeMinutes` and the stage fields may be omitted or null; stage fields are left out of responses when absent. Unknown keys are rejected at any level. Body ≤8 KiB (413). Malformed JSON is 400. More than 8 people is 409 `too_many_people`.
- **Storage**: `sleep.json` in the data dir, written temp + fsync + rename with mode 0600. Entries not updated for 48 h are dropped on load, on every request, and by a 10-minute sweep (persisted and broadcast). Rejected writes change nothing; an identical PUT broadcasts nothing. Bodies and values are never logged.

## Shared Ambient live stream

`/v1/background/now` (and the `background` WebSocket topic) carries `stream`, the same pick for every screen's Ambient "live" mode, or `null` when nothing is confirmed live:

```json
{"kind":"iss","id":"nasa-iss","title":"Live High-Definition Views from the International Space Station (Official NASA Stream)",
 "provider":"NASA","url":"https://www.youtube.com/watch?v=ROboUHfPUrU",
 "embed_url":"https://www.youtube.com/embed/ROboUHfPUrU?autoplay=1&mute=1&playsinline=1&rel=0",
 "is_youtube":true,"video_id":"ROboUHfPUrU","live":true,"source":"youtube-live-check",
 "reason":"rotation","checked_at":"…","rotates_at":"…","launch":null}
```

`kind` is `launch_webcast | pad_cam | iss | nasa_live`. Priority: (1) a live LL2 launch webcast (`vid_urls[].live`, NET within −12 h/+3 h; YouTube preferred, then LL2 priority; `source:"ll2"`, `embed_url` null for non-YouTube); (2) a live pad cam whose `pads` substrings match the pad/location of a launch within `pad_window_hours` (24); (3)/(4) otherwise a rotation every `rotate_seconds` (1800) through live ISS → NASA Live → pad cams. The slot is wall-clock based, so all screens agree; `rotates_at` is the slot end. A stream change is broadcast without rotating the background image.

Streams come from `[streams]` in `wallhub.toml` (see `wallhub.example.toml`; defaults: NASA ISS, Sen 4K ISS, NASA Live, NSF Starbase/Space Coast, LabPadre Starbase/Cape). No YouTube API key: `channel` + `match` reads the channel's `/streams` page and takes the first live-badged video whose title contains `match`; `channel` alone reads `/live` (canonical watch id + `isLiveNow`); `video_id` reads that watch page. Each entry is rechecked every `ttl_seconds` (720); errors back off `ttl·2ⁿ` to 6 h, a stream survives errors only while its last confirmation is under two TTLs old, and not-live streams are dropped. State is in `streams.json`. These are scraped HTML pages: if YouTube changes its markup, streams drop to `null` rather than showing wrong data.

## Caching and backgrounds

LL launches/events: 30 min; previous: 1 hour; astronauts: 6 hours; programs: 24 hours. ISS: 10 sec; news: 15 min; headlines: 20 min; APOD: 6 hours; NASA search: 24 hours. Each feed retains last-known data on disk, with exponential backoff and numeric/date `Retry-After` handling. Restart honors saved retry deadlines. Failed feeds do not block other routes. Outbound responses are bounded at 4 MiB, images at 16 MiB. Media uses a configurable 256 MiB default disk cap and oldest-file eviction. URL hashes form filenames; only HTTPS NASA/SpaceDevs hosts (including their two named DigitalOcean CDN hosts) and raster image MIME types are accepted, redirects disabled. Video URLs are metadata; the hub does not download/proxy livestreams.

**Headlines.** `[headlines]` in `wallhub.toml` lists 1–8 HTTPS RSS/Atom feeds (`feeds = [{ name = "NPR News", url = "https://feeds.npr.org/1001/rss.xml" }]`), `max_items` (default 10) and `ttl_seconds` (default 1200). Defaults: NPR News, BBC World, PBS NewsHour. AP top-news RSS is not used: apnews.com returns HTTP 403 to non-browser clients (checked 2026-11-14). Each feed is fetched independently (2 MiB bound, no redirects); a failing feed backs off exponentially (honoring `Retry-After`) and keeps serving its last-good items. Items are HTML-stripped, entity-decoded, length-bounded and http(s)-only, then deduplicated by URL (query/fragment/`www.` ignored) and normalized title, picked round-robin across sources and sorted newest first. Top-level `error` is set only when every feed is failing; per-feed status is in `data.sources`. Restarts restore the saved items and retry deadline.

**APOD.** `api.nasa.gov/planetary/apod` (with `thumbs=true`) is validated before use. As of 2026-11-14 it intermittently returns HTTP 500 and otherwise answers every recent date with a scraped placeholder (`title:"NASA Science"`, NASA logo `url`) since APOD moved to science.nasa.gov; such responses are rejected. A real `NASA_API_KEY` only lifts the DEMO_KEY rate limit (10/hour per IP); it does not fix the placeholder. Video days use the API thumbnail as `url` with `media_type:"image"`, `original_media_type:"video"` and `video_url`. When APOD fails, `/v1/apod` serves the last good APOD (up to 7 days old) with `stale:true`, otherwise a daily-stable NASA Image Library nebula/galaxy image in APOD shape (`source:"nasa-images"`, `fallback:true`, `nasa_id`). APOD retries start at 30 minutes and double to 6 hours, honoring `Retry-After`. `data.source` is `apod` or `nasa-images`.

The director uses the dashboard's curated NASA catalog and weights: theme, time, rain/storm/snow, northern-hemisphere seasons/holidays, calendar keywords, launches. It avoids five recent choices. Shared featured missions drive the background during the launch window or while explicitly pinned/live. A constant conservative `scrim:0.65` is provided; adaptive luminance analysis remains a client responsibility. Bundled wallpaper URLs (`img/...`) refer to the existing frontend bundle; copyrighted artwork is not copied into this service. Remote image failure leaves the source URL available; the client should retain its previous scene or bundled fallback.

HA is optional: configure `ha_url`, `calendars` and `HA_TOKEN_FILE`. Reads `/api/states` every minute and each selected calendar's REST events every five minutes. Sun/weather fields inform scenes; without sun data, explicit 06:00/18:00 local fallback times are used. Calendar raw payloads stay in private local cache and never enter public REST/WS snapshots; background exposes the matched rule and event start, not its title. No HA service calls or alarm/TV controls are performed.

## Collector semantics and privacy

```sh
flightday-usage --host example-host --url https://wallhub.example/v1/usage \
  --token-file /path/to/private-token --interval 300
```

`--dry-run` prints schema-compatible JSON and never posts. `--home` overrides HOME/USERPROFILE for fixtures. Default is one collection/upload; `--interval` repeats at a minimum of 30 seconds. Upload failures are retried on the next interval. `WALL_USAGE_HOME`, `WALL_USAGE_HOST`, `WALL_USAGE_URL`, `WALL_USAGE_TOKEN[_FILE]` provide environment alternatives. File scanning does not follow symlinks and only reads `.jsonl`; lines over 4 MiB are skipped and reported. Large histories are rescanned each interval; incremental cursors are a future optimization.

Claude message/request IDs deduplicate repeated records. Codex cumulative counters become deltas, deduplicated by session/counter snapshot; cached input is not double-counted. Today means UTC midnight; week means rolling seven days. Requests count observed nonzero usage events, not guaranteed billing requests. Missing model metadata is `unknown`. Log rotation, missing files or oversized records can undercount; diagnostic counts go to stderr.

Costs are omitted by default. Supply `--prices prices.json` with model IDs mapped to explicit API dollars per million tokens, e.g. `{"synthetic-model":{"input":1,"output":2,"cache_read":0.1,"cache_write":1.25}}`. These are operator estimates, not subscription bills or current vendor pricing. Codex five-hour/weekly limits are emitted only from recent reported windows of 300/10080 minutes. Claude limits require explicit local rate-limit metadata or the optional OAuth adapter described below. Titles/statuses are emitted only when explicit `session_meta.title` and recognized `status` fields both exist; never inferred from prompt/response text. Most current CLI logs omit them. T3 usage and metadata collection is described below. The aggregator can accept other collectors' schema-compatible metadata, thread and machine fields, but rejects unknown fields recursively and limits report size to 2 MiB.

Usage is stored per host, replaced atomically (not cumulatively added on repeated uploads), rejecting older reports and future timestamps. GET keeps each host's original `generated_at` so clients can show offline/stale hosts. Read endpoints are unauthenticated for a trusted home LAN; use a firewall and TLS/auth reverse proxy for remote access. CORS is denied unless exact origins are configured. Never expose the raw port publicly. Data directories include private usage/calendar metadata; protect them and backups.

## Optional configured deployment

Mount your TOML at `/etc/wallhub.toml` and set `WALLHUB_CONFIG` to that path.
Mount private credential files separately and ensure uid 65532 can read them.
Back up the named volume to retain preferences and usage. Corrupt stored usage or
preferences fail startup rather than being overwritten. `examples/wallhub.service`
is a generic systemd alternative. Private household collector/AI templates live in
`deploy/house/` and are excluded from public exports.

## Verification and release limits

```sh
cargo fmt --all --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo build --locked --bins
python3 deploy/house/scripts/smoke.py  # opt-in real APIs + real local dry-run, localhost only
```

The smoke script uses cached responses across runs, tests REST, WebSocket snapshot/preferences pushes, synthetic authenticated upload, then runs the local collector without uploading real results. It writes sanitized status results to ignored `.local/`. CI runs Rust checks on Linux/macOS/Windows plus Docker build; CI has not run remotely. Docker and Linux/Windows runtime validation remain deployment gates.

See [VALIDATION.md](VALIDATION.md) for observed results. Choose the production API/NASA key, home timezone, HA calendar/weather entities, client CORS origins and optional price table before installation. NASA/LL media credits remain attached; API metadata/catalog references are not a blanket license to redistribute third-party imagery. API references: [LL docs](https://ll.thespacedevs.com/docs/), [NASA APIs](https://api.nasa.gov/), [Axum](https://docs.rs/axum/latest/axum/). The supplied local `SPEC.md` is ignored and excluded from Docker because it contains private deployment context.

## T3 metadata source

`flightday-usage` automatically reads the selected home's `.t3/userdata` when present. Configure with `--config collector.toml`:

```toml
[t3]
include_titles = false
include_details = false
```

Use `--no-t3-titles` to suppress both thread and project titles. No titles are derived from messages. The new optional `t3` object travels inside the existing authenticated host usage upload; `/v1/t3` returns `{generated_at,hosts:[{host,generated_at,stale,summary}]}`. `stale` means the host report is older than ten minutes. Counts are running runs (including embedded subagents), nondeleted threads without a running run (`idle`), and terminal runs completed since UTC midnight (`finished_today`). `agents` lists running and terminal runs from the last 24 hours, bounded to 256 with running entries first. Child-thread subagents are counted through their own runs. `prs` contains up to 256 linked URLs, excluding known closed/merged snapshots; missing state means unknown, not confirmed open. Metadata may itself be stale in T3.

Supported inputs are scan-cache version 15 and Cursor account-cache version 1. Model indexes and token columns were verified against the installed T3 decoder. Read both stable and tail records; deduplicate explicit keys and repeated session events across files. Reasoning tokens are already part of output and are not added again. Validated matching providers replace CLI totals after streaming the logs, preventing double billing while retaining CLI rate-limit metadata. Unknown/malformed caches retain CLI fallback. Grok, Pi, Gemini and Antigravity source IDs are supported when present; Cursor Gemini models remain under provider `cursor`. Empty or stale caches and incomplete retained coverage can undercount; these are cached observations, not a live provider query. Costs remain omitted unless an explicit price table is supplied. Account identifiers, cache paths, session IDs and raw records are never emitted.

SQLite reads use a temporary private database/WAL copy with `mode=ro`; original files are only copied, never opened through SQLite, locked, checkpointed or modified. Size/mtime changes during copying discard that snapshot. This is best-effort consistency, not a transactional backup. Oversized IDs are mapped to stable SHA-256 identifiers. Missing tables/required columns mark activity unavailable; optional columns are detected at runtime. Queries select explicit metadata columns and the scalar JSON leaves `modelSelection.model` and PR `state`. No message, turn-item, event or search tables are queried. Secrets, Clerk tokens, attachments, runtime credentials and message text are never read. Temporary snapshots are removed when collection ends.

The first host report establishes a baseline. Subsequent durable uploads broadcast `agent_started` for newly observed running IDs and `agent_finished` for observed running-to-terminal transitions, carrying `{host,agent}`. Duplicate uploads and restarts do not replay these transitions. Missing agents and unavailable snapshots do not imply completion. Runs entirely between collection intervals may be missed. These are sampled notifications, not a guaranteed event log or direct Sonos control.

## Home location and ISS overhead

With HA configured, the hub reads authenticated `GET /api/config` immediately at startup and every six hours, taking latitude, longitude, elevation (meters), and time zone. A failed/invalid response clears the discovered location. An explicit override takes precedence:

```toml
[home]
lat = 40.0
lon = -75.0
# elevation = 0.0
# time_zone = "America/New_York"
```

The example coordinates are illustrative. Both coordinates are required; `0,0` is unset and logs a warning. No coordinates are logged or exposed in REST/WS. HA configuration is not stored in the public feed cache. Without location, existing HA sun/fixed-time fallback behavior remains and overhead is unavailable. An explicit `0,0` override disables location even when HA supplies one.

The director uses approximate [NOAA solar equations](https://gml.noaa.gov/grad/solcalc/solareqns.PDF) for daypart and next sunrise/sunset (five-minute resolution; null crossings in polar day/night). HA's location time zone governs the director unless an override supplies its own; otherwise configured hub timezone applies. `/v1/iss/overhead` computes elevation from a fresh ISS position and altitude using a spherical Earth and home elevation. Above 10 degrees emits `iss_overhead` on entry; below the horizon is false, and absent/stale/error data returns `available:false`. Positions older than 60 seconds are rejected. This is geometric overhead, not a promise of naked-eye visibility, clear weather or a predicted pass. Clients receive current overhead state in the initial WebSocket snapshot.

## Mission Control 2.0 backend

New routes (also described by `/openapi.json`):

| Route | Response |
|---|---|
| `/v1/objects` | `{generated_at,data:[{id,name,epoch,element_age_seconds,elements_stale,available,position}],source}`. IDs are decimal NORAD numbers as strings, including six-digit IDs. Position has UTC `time`, WGS84 `latitude`/`longitude` in degrees, `altitude_km`, inertial speed `velocity_km_s`, TEME position/velocity vectors. |
| `/v1/objects/{id}/track` | `{id,epoch,source,points}` at 30-second spacing, default past 90 through future 90 minutes. `?minutes=-90` means past 90 through now; `?minutes=90` means now through future 90. Other signed values within ±90 accepted; outside bounds returns 400. |
| `/v1/objects/{id}/passes` | Next 12 passes within 24 hours, UTC `rise`, `culmination`, `set`, `max_elevation_deg`, `visible`; 15-second sampling. Missing HA/override home returns `available:false` without coordinates. |
| `/v1/deep-space` | Cache envelope; `data.objects` contains JWST and Orion availability. Geometric ICRF equatorial heliocentric/geocentric vectors in km, Earth/Moon center distances, and UTC epoch. Positions are at the stated cached epoch. |
| `/v1/launches/{id}/trajectory` | `available`, `estimated:true`, family, inclination/azimuth assumptions, NET-based MET, current point, 10-second ascent points and indicated RTLS/ASDS paths. Unknown/stale/incomplete/not-in-flight cases return a reason. Unknown launch returns 404. |

CelesTrak uses `gp.php?GROUP=stations&FORMAT=JSON`, Hubble `CATNR=20580`, and Tiangong `CATNR=48274` only if missing from stations. Crew Dragon and Starliner are selected by name; crew occupancy is not independently verified. Cargo Dragons are excluded. OMM JSON supports catalog numbers beyond the legacy TLE format. SGP4 uses the crate's WGS72/AFSPC compatibility mode; Earth conversion uses GMST and WGS84 without polar motion/EOP. Elements older than three days are flagged; older than seven days produce no position/track/pass predictions. Fetch freshness is separate from orbital epoch age.

One shared disk cache reserves a ≥2-hour retry deadline before requests, adds jitter, and retains last-known elements. In accordance with [CelesTrak's usage policy](https://celestrak.org/usage-policy.php), any non-200 response stops all CelesTrak polling, persistently across restarts. Network/parse failures also stop conservatively. Inspect the `HALTED` reason in `elements.json` and investigate the cause before clearing its `error` field with the hub stopped; retain `next_attempt` and cached data. Do not delete the cache to retry repeatedly. Use one hub and preserve its data volume.

Pass visibility is an estimate: at some sampled point elevation must be ≥10°, the home Sun below −6°, and the satellite outside a cylindrical Earth shadow. Clouds, terrain, brightness and penumbra are not modeled. Rise/set are geometric horizon crossings with up to 15 seconds sampling uncertainty; tangential short passes can be missed. These are visualization predictions, not operational tracking.

[Horizons API](https://ssd-api.jpl.nasa.gov/doc/horizons.html) requests are serial, hourly, bounded and cached on disk. Errors retain last-known vectors and delay retries at least two hours, honoring `Retry-After`. JWST is target `-170`. Orion is requested only with fresh LL `In Flight` Artemis/Orion evidence, using the name `Orion` unless `orion_horizons_id` is configured. An ambiguous name or missing ephemeris is explicitly unavailable. Because LL may mark a launch successful while its spacecraft mission continues, configure a confirmed mission-specific ID plus a dated `orion_active_until` RFC3339 timestamp to activate that mission independently. No historical Orion ID is assumed for a new mission.

Trajectory profiles cover Falcon, Starship, New Glenn, Electron, Atlas/Vulcan and SLS. They use smooth nominal ascent curves and great-circle downrange geometry. Inclination comes from LL numeric metadata, or explicit ISS/SSO/polar/GTO assumptions; unknown LEO inclination is unavailable. The ascending azimuth branch is assumed, and doglegs/range restrictions are not modeled. RTLS returns to the pad vicinity; ASDS defaults to 600 km downrange only when LL explicitly indicates an attempted ASDS landing. MET uses NET, not verified liftoff, and stops at each profile's modeled ascent cutoff. Clients should use an identified published orbital object after ascent; the hub does not guess a launch-to-NORAD association.

Flight Club investigation: its [API documentation](https://api.flightclub.io/swagger-ui/index.html) and mission metadata were publicly readable, but `GET /v3/simulation/{id}?includeData=true` returned **403 Access Denied without authentication** on 2026-11-13. No public unauthenticated trajectory access was established, so the analytic fallback is used.

Send `{"subscribe":"objects"}` over `/v1/stream` for `{topic:"objects",data:<objects response>}` at 1 Hz; `{"unsubscribe":"objects"}` stops it. No additional upstream requests occur per subscriber. Slow socket writes time out, missed timer ticks are skipped, and existing topics remain compatible. Horizons refreshes broadcast `deep-space`.

Opt-in live smoke: `cargo run --locked --example mission_smoke`. It uses only the new public sources, preserves `.local/mission-smoke` between runs, never connects to HA, and does not deploy. Do not remove that cache between runs within two hours.

## Collector transport and memory follow-up

`flightday-usage --config` controls T3 title inclusion; it does not disable CLI scanning. Every run scans Claude/Codex JSONL with a bounded line buffer, then validated T3 totals replace corresponding CLI totals. CLI rate-limit metadata survives this replacement. Empty/outdated T3 usage does not replace current CLI totals. Diagnostics separately report scanned files, skipped lines, T3 source selection and serialized upload size. A first scan can take tens of seconds; it is not incremental.

T3 usage caches use two streaming JSON passes: a small provider/model index, then individual usage records. Unknown fields and old records are discarded without constructing a whole-file JSON tree. Input remains capped at 128 MiB, and recent deduplication state at 100,000 records; unsupported, changing, or over-budget caches retain CLI fallback. CLI histories already use bounded 4 MiB line reads. SQLite activity remains a private read-only snapshot, separate from usage-cache streaming.

The client and server share a **2 MiB** maximum serialized report size. The client validates before upload. Server authentication occurs before body parsing; 401 means token/host mismatch, 413 means body size, 422 means schema/metadata/timestamp validation, 409 means older report, and 507 means storage failure. Responses carry a non-secret `x-wallhub-error` code and JSON error; server logs and client diagnostics expose codes/status only, never tokens, URLs, payload values or arbitrary server bodies. Unknown fields remain rejected to protect the counts-only contract. Upgrade the server and collector together; a locally updated collector cannot repair a deployed older server. Both new and legacy reports without `t3` are accepted.

## Account plan limits and count-only T3 stats

The clarified usage contract is **account plan percentages and reset times**, distinct from local token/cost totals. `GET /v1/limits` returns `{generated_at,limits:[{provider,account,window,used_percent,resets_at,observed_at,source,stale}],unavailable:[provider IDs]}`. The same object appears as `snapshot.data.limits` and in `limits` WebSocket updates after uploads. Host reports carry optional `account_limits`; old reports remain accepted. Each provider/account/window selects the freshest observation, never a sum. Staleness is recomputed on reads after ten minutes or when the reset passes; clients should advance staleness locally between updates. An expired observation is retained, never silently reset to zero.

Accounts default to `host:<host>` because session logs do not establish account identity. Set matching non-secret `limits.claude_account` / `limits.codex_account` aliases across collectors ONLY when they belong to the same account. Change aliases after switching accounts; mixed-account historical logs cannot be attributed reliably. Reset times can be null if upstream omitted them. Unknown quota denominators are never estimated from token, request, or cost totals.

Local inspection found no plan quota fields in T3 scan-cache v15, Cursor account-cache v1, or the allowlisted provider-session runtime metadata. Codex token-count rate-limit observations are collected even when token usage info is null, ordered by observation timestamp, with absolute resets or observation-relative `resets_in`. Claude's explicit `rate_limits` metadata is supported when present. Unlisted message/content fields are skipped by typed deserialization. Cursor/Antigravity (including Gemini Hydrogen) token totals remain supported, but their **plan limits are unavailable** until an explicit quota source is established. No Cursor/Google credential scraping or guessed endpoint is implemented.

Optional fetchers are disabled by default; see `flightday-usage.example.toml`. Enabling `limits.claude=true` reads Linux-style `~/.claude/.credentials.json`; macOS Keychain is not implemented. Enabling `limits.codex=true` reads `~/.codex/auth.json`. Only existing access tokens are used; no refresh, sign-in, generation, or account mutation occurs. Hardcoded GET hosts, redirects disabled, system proxies disabled, eight-second request timeout, 1 MiB response bound, and generic error diagnostics prevent credentials or response bodies entering logs. Never place credentials in TOML.

These experimental adapters use:
- Claude: `https://api.anthropic.com/api/oauth/usage`, OAuth beta header; `five_hour`, `seven_day`, Opus/Sonnet and known app-specific weekly utilization/reset fields. Anthropic does not publish the CLI implementation as open source; shape evidence is the [first-hand Claude Code issue report](https://github.com/anthropics/claude-code/issues/84995). This is not a stable public API guarantee.
- Codex: `https://chatgpt.com/backend-api/wham/usage`, optional ChatGPT account header; `rate_limit.primary_window/secondary_window`, used percent, duration, reset timestamp/relative seconds. Verified against the [official Codex backend client](https://github.com/openai/codex/blob/main/codex-rs/backend-client/src/client.rs) and [usage request implementation](https://github.com/openai/codex/blob/main/codex-rs/backend-client/src/client/rate_limit_resets.rs). This is the Codex plan allowance; it does not establish quotas for every ChatGPT product.

Fetcher cache lives in `~/.cache/flightday/limits` and stores only normalized observations and retry deadlines. Every attempt reserves at least five minutes before credential reads/network activity, including failures; longer Retry-After is honored. Fresh local observations take precedence over requesting the provider. Atomic cache replacement and per-provider/account directory locks serialize collectors. After a process crash, remove an orphaned `*.lock` directory only after confirming that no collector is running. Corrupt caches fail closed. No provider HTTP request was needed for the default local dry run.

T3 defaults: `include_titles=false`, `include_details=false`. Details and titles require separate opt-ins; count-only mode suppresses agent IDs, PR URLs and transition toasts. Counts include running and idle activity, completed/failed/cancelled/interrupted runs today and rolling seven days, distinct active threads grouped by provider/model for runs requested today, and reachable unfenced/unexpired peers within ten minutes plus this collector. A thread active under multiple models appears once in each group. Dates use UTC. Missing peer schema yields null. PR counts deduplicate URLs and use snapshot `createdAt/created_at`, never `linked_at`; missing/invalid creation timestamps yield null. An empty PR table yields zero, describing only the local projection's coverage.

For a terminal dry run containing only plan observations and T3 stats:

```sh
cargo run --locked --bin flightday-usage -- --dry-run --summary-only --no-t3-titles
```

No real usage is uploaded in dry-run mode. OAuth GETs still require their explicit config opt-in.

## AI news and daily brief

**Feeds.** `[ai_news]` in `wallhub.toml` has the same keys as `[headlines]` (`feeds`, `max_items` default 20, `ttl_seconds` default 1800) and uses the same fetcher: per-feed backoff, last-good retention across failures and restarts (`ai_news.json`), HTML stripping, URL/title dedupe, round-robin fairness, newest first. A feed may add `keywords = ["LLM", "Hugging Face"]`; then only items whose title contains one of them as a whole word or phrase (case-insensitive) are kept, and an empty filtered result is not an error. Defaults (each checked 2026-11-14 from Omarchy):

| Name | URL | Note |
|---|---|---|
| Anthropic News | `raw.githubusercontent.com/Olshansk/rss-feeds/main/feeds/feed_anthropic_news.xml` | anthropic.com has no RSS/Atom feed (`/rss.xml`, `/news/rss.xml`, `/news/feed`, `/feed.xml` all 404); this community feed is generated hourly from anthropic.com/news |
| OpenAI News | `openai.com/news/rss.xml` | official |
| Google DeepMind | `deepmind.google/blog/rss.xml` | official; always gzip-encoded, so reqwest's `gzip` feature is enabled |
| Hugging Face | `huggingface.co/blog/feed.xml` | official |
| Simon Willison | `simonwillison.net/atom/entries/` | blog entries only (not link/quote posts) |
| Import AI | `importai.substack.com/feed` | weekly newsletter |
| Hacker News | `hnrss.org/frontpage` | front page (20 items), filtered by `ai_news::DEFAULT_HN_KEYWORDS`; `?count=` returned 502 |

Every item has `id`: 16 hex digits of SHA-256 over the normalized URL, stable across refreshes (also added to `/v1/headlines`).

**Brief.** `POST /v1/ai/brief` takes `{generated_at, model, tool, bullets:[{text,source_title,url}], item_ids:[...]}` (unknown fields rejected, 64 KiB limit). Auth uses any collector token from `collector_tokens_file` (checked before the body is parsed; the matching host is stored as `posted_by`), so no new secret is needed. It returns 422 `{error:"invalid_brief",detail}` unless: there are 1–10 bullets; every bullet URL is an item in the current `/v1/ai/news` cache and that item's id is in `item_ids`; every `item_ids` entry is a current, unique id (1–50); `generated_at` is within the last 48 h and not in the future; and text fields are non-empty after sanitizing (text ≤400, source_title ≤200, model/tool ≤64 characters). Accepted briefs are persisted atomically (`ai_brief.json`), broadcast on the WebSocket as topic `ai_brief` and included in the initial `snapshot` as `ai_brief`. `stale` is true when `generated_at` is over 26 h old.

## Optional external planner triggers

`POST /v1/comfort/replan` and `POST /v1/house/check` require preferences authentication.
They queue bounded signals only when `WALLHUB_COMFORT_TRIGGER_DIR` is explicitly set.
Each allows two requests per local day; house-check returns 409 while pending. A daily
cap returns 429 with `next_allowed`; absent trigger configuration returns 503.
House-only generators, units and runbooks are preserved in `deploy/house/` for private export.

## Flight Day Hub: first run

```sh
docker run -d --name flightday-hub --restart unless-stopped -p 8787:8787 -v flightday-hub:/data ghcr.io/collincraig/flightday-hub:1
```

The image tag is delivered by FE-B2. No config file is required. Expected ready line:
`Flight Day Hub ready on 0.0.0.0:8787 — Home Assistant → Flight Day → Hub`.
The token is never logged; `/data/prefs-token` is generated with mode 0600. Explicit
`WALLHUB_PREFS_TOKEN[_FILE]` takes precedence. Keep the volume for restart persistence.
See `compose.yaml` for the equivalent Compose example. Enter the hub URL in
Home Assistant → Flight Day → Hub; automatic integration pairing belongs to FE-B4.

Optional TOML `[weatherkit]`: `team_id`, `key_id`, `service_id`, `country_code`
(two uppercase letters), with `key_file` (or `WEATHERKIT_KEY_FILE`) pointing to your private key.
Absent identifiers or key leave nowcast unavailable. Absent HA leaves home-dependent
features unavailable unless `[home]` is explicitly configured. No coordinates are guessed.
Top-level `comfort_timezone` (or `WALLHUB_COMFORT_TIMEZONE`) sets the daily trigger
budget zone; otherwise it follows HA home time zone, system `TZ`/zoneinfo, then UTC.
Existing trigger caps, ledgers and dispatch behavior remain unchanged.

No telemetry, accounts or Flight Day cloud. Traffic is local plus the public APIs
listed in this README and source. Private house deployment files are quarantined in
`deploy/house/` for private export; never include that folder in a public release.
Use the project shared `oss/privacy-guard/` on the exportable hub tree before release.

## Agent control

Optional and disabled when `[agent]` is absent. The coordinator must complete HA-AG-1/2 before enabling: create the non-admin local-only `flightday-agent` HA user/token and house/per-agent kill helpers defaulted off. This batch does not deploy production.

Required `[agent]`: `relay_url` (origin only), `device_key_file`, `ha_token_file`; existing `ha_url` selects HA. Expect `~/.config/flightday-agent/device.pem`, PKCS#8 Ed25519 PEM, mode 0600 inside a 0700 directory outside repositories. Use absolute paths in TOML (`~` is not expanded). The relay owner registers its public key. Optional independent result signing: `result_key_file`, `result_kid`.

All entity IDs come from private `[agent.entities]`: `climate`, `vacuum`, `[agent.entities.lights.<key>]` (`entity`, `bedroom`) and `[agent.entities.roles]`. Roles are `agents`, `agent_<id>`, `alarm_master`, `sleep_mode`, `launch_state`, `wake_override`, `comfort_status`, `goodnight`, `alarm_<day>`, `wake_<day>` and `temperature_<period>`; days are mon…sun and periods night/wake/day. No real-device defaults. Missing roles refuse safely. Put actual IDs only in your private house configuration.

The `/v1/agent/*` control plane includes durable confirms, activity/Undo, registry/pause, device-approval pairing (`pair/window`, `pair`, `pair/{pendingId}`, plus explicit pending/approve/deny aliases), notes, local hashed bearer-token requests, projection and result public keys. Management uses the existing prefs bearer; local request/result/state routes use per-agent bearers. See [agent-control.md](docs/agent-control.md) for routes, safety behavior, transport alignment, tests and remaining enablement gates.
