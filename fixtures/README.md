# Flight Day fixtures

The canonical source for every app and the site. Edit only here. Builds copy the files:


| Consumer | Reads |
|---|---|
| Web/Android (runtime) | `fixtures/demo-house/`, relative to the web root. `apps/android/build.sh` and the static `/demo` build copy it to `apps/web/fixtures/demo-house/`; that copy is gitignored |
| Apple | Resource folder `DemoHouse`, an XcodeGen folder reference to the canonical `fixtures/demo-house/` |
| Site | `tools/capture-sample.cjs` and the `/demo` build read the canonical `fixtures/demo-house/` |
| Integration tests (FE-H4) and client conformance tests (FE-W1, FE-A1) | `fixtures/synthetic-homes/*.json` |

Everything here is fictional. **No real person, address, device serial or house data**; privacy-guard runs on this folder.

`demo-house/model.json` includes the HA-API-V3 §6 person-style `entity_info` projection for every list entity, role entity, TV, remote and streamer. All canonical entries are controllable; all demo scenes are runnable. Names and platform IDs come from the synthetic HA registry, with entity area → device area → null. Regenerate it deterministically with `node fixtures/_tools/update-demo-entity-info.mjs` after changing devices or roles; the full `gen_demo_house.py` generator runs this step automatically. Do not edit the generated web copy.

The web demo engine derives paired-screen variants from this canonical person model: room lists are projected by area, `control:none` lists are empty, and module-gated display-only roles change on each model push. Its in-memory simulator does not expose registry websocket commands. Static packaging rejects an old fixture paired with a client that has removed registry fallback; the device-control capture audit compares house-screen controls against the canonical fixture, so empty delivered lists cannot hide a regression.

## Folders

- `synthetic-homes/` (FE-D5): four homes used as the suggestion-engine conformance test (ROLES §6): studio flat, family
  house, power-user house, and **bare minimum** (a fresh HA with one calendar and no devices: the core-with-zero-roles case).
- `demo-house/` (FE-D3): the fictional household behind demo mode. See `design/DEMO-HOUSE.md`.
- `go-no-go/` (FE-D7): 21 test vectors for the briefing verdict. See `design/GO-NO-GO.md`.
- `_tools/`: the generators and checkers, including non-normative reference implementations of ROLES §6 and GO-NO-GO.

## The HA snapshot format (shared by both folders)

An HA snapshot uses the same shapes HA's websocket API returns, so a fake transport can answer from it unchanged:

```json
{
  "config":   { "location_name": "…", "latitude": 0, "longitude": 0, "elevation": 0, "unit_system": "metric|us_customary",
                "time_zone": "Area/City", "country": "XX", "language": "en", "version": "2026.11.1" },
  "areas":    [ { "area_id": "bedroom", "name": "Bedroom", "floor_id": null, "aliases": [], "icon": null } ],
  "devices":  [ { "id": "dev_bedroom_speaker", "name": "Bedroom speaker", "name_by_user": null,
                  "manufacturer": "…", "model": "…", "area_id": "bedroom" } ],
  "entities": [ { "entity_id": "media_player.bedroom_speaker", "platform": "sonos", "device_id": "dev_bedroom_speaker",
                  "area_id": null, "name": null, "original_name": null, "entity_category": null,
                  "disabled_by": null, "hidden_by": null } ],
  "states":   [ { "entity_id": "media_player.bedroom_speaker", "state": "idle",
                  "attributes": { "friendly_name": "Bedroom speaker", "supported_features": 410125, "volume_level": 0.2 } } ],
  "services": { "notify": ["mobile_app_sams_phone"] }
}
```

- `config` ↔ `get_config`. `areas`, `devices` and `entities` ↔ the three `config/*_registry/list` results. `states` ↔
  `get_states`. `services` is a reduced `get_services` (only the domains the fixtures need).
- Entities that are in `states` but missing from the registry are allowed (YAML or template entities). Their area is null.
- **Bit values used:**
  - media_player: VOLUME_SET 4, PLAY_MEDIA 512
  - climate: TARGET_TEMPERATURE 1, TARGET_TEMPERATURE_RANGE 2
  - weather: FORECAST_DAILY 1, FORECAST_HOURLY 2
  - todo: SET_DUE_DATE 16, SET_DUE_DATETIME 32

## Synthetic home files

Each `synthetic-homes/<id>.json` has these fields:

| Key | What |
|---|---|
| `fixture`, `id`, `version`, `description` | Identification |
| `ha` | An HA snapshot (above) |
| `expected` | What `flightday/roles/suggest` must return:<br>• `home`, `rooms`, `modules`<br>• `people`: id, person, wakes, notify, plus `ask`<br>• `roles`: for every role, `{pick, confidence, ask}`. Scores and reasons are left free so tuning doesn't break the test<br>• `defaults`: the entity defaults derived from HA config, such as `time_format` |
| `accepted_config` | The ROLES v1 document you get when a person accepts every pre-selected pick. It must validate against `design/contracts/roles.v1.schema.json` |

**Conformance rule.** An implementation passes when, for every home:
1. every `expected` value matches exactly, with list order significant (ROLES §6.3 ordering);
2. building a config from its output gives `accepted_config`.
