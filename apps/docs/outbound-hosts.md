# Web outbound hosts

Reviewed against the web source on 2026-11-14 for FE-H9. The HA shell lives at
`/flightday/`; script, CSS, font, fixture, Earth texture, Apple Weather mark and
bundled audio URLs are relative to that directory. No remote script or font CDN
is required. This is a source audit, not a live network capture.

## Browser fetch connections

These are the complete fixed third-party HTTP origins called by the current
browser clients. All use HTTPS on port 443. `js/net.js` fetches directly in a
browser; its Android same-origin proxy is not present in the HA shell. A working
hub answers space requests first; the public API calls are fallback paths when
it is unreachable. Background APOD requests are independent of that fallback.

| Exact host | Request paths / purpose | Source |
|---|---|---|
| `ll.thespacedevs.com` | Production Launch Library `/2.3.0/launches/upcoming/`, `/events/upcoming/`, `/astronauts/`, `/expeditions/`, `/programs/`: launches, events, crew/station grouping and programs | `web/js/space.js` |
| `lldev.thespacedevs.com` | Same Launch Library paths when the user selects the development API; optional, not the default | `web/js/space.js` |
| `api.spaceflightnewsapi.net` | `/v4/articles/?limit=14`: space headline feed | `web/js/space.js` |
| `api.wheretheiss.at` | `/v1/satellites/25544/positions`: current and nearby ISS fixes for position/track | `web/js/space.js` |
| `api.nasa.gov` | `/planetary/apod`: recent Astronomy Picture of the Day background metadata; configurable key, public DEMO_KEY fallback | `web/backgrounds.js` |
| `api.weather.gov` | `/alerts/active?point=…`: weather alerts near the configured home location | `web/data.js` |
| `api.open-meteo.com` | `/v1/forecast`: home current/hourly/daily forecast and launch-pad wind/gust/cloud/precipitation forecast | `web/data.js`, `web/js/flight.js` |
| `geocoding-api.open-meteo.com` | `/v1/search`: explicitly submitted city search in standalone weather setup | `web/js/onboarding/standalone.js` |

A parent-shell policy that permits all eight current fixed fetch origins is:

```text
connect-src 'self' https://ll.thespacedevs.com https://lldev.thespacedevs.com https://api.spaceflightnewsapi.net https://api.wheretheiss.at https://api.nasa.gov https://api.weather.gov https://api.open-meteo.com https://geocoding-api.open-meteo.com;
```

Remove the development origin if the development API is intentionally unavailable
in the shell. CSP permission does not bypass provider CORS, quotas or availability.
There is no browser RSS/Atom client: the space news feed is the JSON API above;
general briefing headlines arrive from the configured hub.

## Images, audio and embedded video

| Exact fixed host | Purpose / policy directive | Source |
|---|---|---|
| `images-assets.nasa.gov` | Curated NASA backgrounds and flagship/program images; `img-src` | `web/js/bgsets.js`, `web/js/space.js` |
| `apod.nasa.gov` | APOD image URLs returned by NASA; the background filter requires `/apod/image/` in the image URL. This is an image-selection check, not an origin security allowlist; `img-src` | `web/backgrounds.js` |
| `www.youtube.com` | `/embed/<id>` iframes for tapped webcast playback and muted ambient live video; `frame-src` | `web/js/app.js` |

**Data-selected image hosts are not a finite list in this code.** Launch Library
launch/event/program/crew image URLs, hub-selected backgrounds, briefing APOD
images, and HA entity pictures retain their supplied URLs. `OW.net.img()` returns
remote URLs unchanged in the browser. APOD URL fields can also supply a distinct
low-resolution host. FE-H9's existing `img-src 'self' data: https:` accommodates
HTTPS image providers without adding them to `connect-src`; replacing that with
an exact-only image list requires an image proxy or a separately enforced URL
allowlist. The two fixed NASA image hosts above are not a claim that every feed
image comes from NASA.

Bundled `audio/*.m4a` and demo `audio/*.wav` play from the shell origin. There is
no fixed public remote audio host. Explicitly configured sleep streams, HA media
art, and hub media paths are runtime supplied; browser Audio uses `media-src`,
and camera MediaSource playback uses `blob:` plus the configured WebSocket below.
The private house radio URL is not part of this public web tree. NASA and
Wikimedia URLs in `audio/CREDITS.md` are provenance links, not runtime downloads.
YouTube's own video/image/CDN requests occur inside its frame; they do not require
those hosts in the parent page's `connect-src`.

## Attribution, documentation and navigation

These are links opened by a person, not browser fetch dependencies; do not add
them to `connect-src` merely to make the links work.

| Exact host | Purpose | Source |
|---|---|---|
| `weatherkit.apple.com` | `/legal-attribution.html`, required Apple Weather attribution when that cached HA weather source is shown. No WeatherKit REST request or signing credential is shipped | `web/js/weather-source.js` |
| `www.accuweather.com` | User-selected forecast/details link using the configured coordinates | `web/js/weather-link.js` |
| `science.nasa.gov` | Daytime Earth texture source-credit link | `web/js/views.js` |
| `www.spacex.com` | Fallback launch information link in launch simulation | `web/js/space.js` |
| `www.youtube.com` | Fallback live-channel link; playable YouTube URLs become the embed above | `web/js/space.js`, `web/js/app.js` |
| `my.home-assistant.io` | HACS repository and integration config-flow redirects in setup | `web/js/onboarding/flow.js` |
| `www.hacs.xyz` | HACS installation documentation if HACS is missing | `web/js/onboarding/flow.js` |
| `flightday.app` | Integration documentation links carried by the synthetic demo model | `fixtures/demo-house/model.json`, copied to `web/fixtures/demo-house/` |

News article URLs, launch information/webcast URLs and integration documentation
URLs can additionally come from feeds/model data; they are external navigation,
not extra API fetch hosts. The source/terms hosts in `web/img/PROVENANCE.md` are
also provenance links, not runtime image downloads: Earth files are bundled.

## Home-origin and configured services

No house IP, hub, go2rtc, usage collector or private stream is a public default.
For FE-H9, HA auth/API/WebSocket requests must use the shell's same origin; the
browser-auth adapter is a separate FE-W6 gate. The shared transport's discovery
probe `http://homeassistant.local:8123` belongs to generic/native setup, not the
same-origin HA-shell CSP allowlist. Do not add an arbitrary HA origin to this CSP.

Optional legacy settings can call user-selected origins: `ha.url` (REST and
`/api/websocket`, entity pictures), `wallhub.url` (REST, `/v1/stream`, cached images
and media), `cams.go2rtc` (`/api/ws`, JPEG frames), `usage.url` (usage JSON), and
`sleep.urls` (audio). Their hostnames cannot be enumerated from public source.
A same-origin HA shell should leave these unconfigured or route them through an
approved same-origin service; supporting remote settings requires an explicit
per-installation policy, not a wildcard `connect-src` allowance.

The synthetic `demo.invalid` origin is intercepted by the demo transport, never a
real service. `images-api.nasa.gov` appears only in the demo transport's permitted
host list: no current app client issues a request to it. Neither belongs in the
shell's required connection list. Demo snapshot mode needs only same-origin data;
live demo space mode uses the space API origins above while weather is synthetic.
