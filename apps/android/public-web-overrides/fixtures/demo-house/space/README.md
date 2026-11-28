# Space snapshot (demo house)

The demo house uses **real, public space data**: launches, events, crew, ISS position and passes, news. Clients label
it **Real**, as they do outside the demo. Two modes:

| Mode | When | Source |
|---|---|---|
| `live` (default) | Curious users, `/demo` on the site, App Review | The normal public feeds: wallhub when it's reachable (it isn't, in the demo), else the client's public-API fallback, with the usual caching and an "as of" time. A demo session must stay inside Launch Library's free budget: **at most one LL request per 15 minutes per device** |
| `snapshot` | Screenshots, store art, the launch film, golden tests | `space-snapshot.json` in this folder, shown with "as of <captured_at>" |

`space-snapshot.json` **isn't committed yet**. FE-W5 adds `tools/capture-space-snapshot` (run on Omarchy in Docker, never
during 08:30–09:15 on alarm mornings). The tool:
- fetches the public feeds once;
- writes `{captured_at, source, launches, events, astronauts, iss, iss_passes_for: {lat: 28.5244, lon: -80.6823}, news}`,
  with each value in the same `{data, fetched_at, …}` envelope wallhub serves.

Rules:
- Re-capture before each batch of store screenshots; the file is then committed.
- Never edit the captured data by hand, and never invent launches. If a capture has no launch within the window a scene
  needs, wait and capture again later.
- News headlines in captures are real public headlines. Check each one before publishing a capture (no tragedies or
  politics in store art).
