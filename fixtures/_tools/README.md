# Fixture tools (design-owned, FE-D3/FE-D5)

The JSON files are canonical. These scripts generated and checked them. Edit the JSON directly, or edit a generator, then
regenerate and run the checks. Node 20+ and Python 3 only, with no dependencies. All of this is light work.

| Script | What | Run |
|---|---|---|
| `gen_synthetic_homes.py` | Writes `synthetic-homes/family-house.json`, `power-user-house.json` and `bare-minimum.json`. `studio-flat.json` is hand-written | `python3 -I gen_synthetic_homes.py ../synthetic-homes` |
| `gen_demo_house.py` | Writes `demo-house/*.json`. Stills and `space/` are hand-made. **After editing a still, update its `sha256` and `bytes` in `demo-house/stills/ORIGINALS.json`** | `python3 -I gen_demo_house.py ../demo-house` |
| `suggest-reference.mjs` | **Non-normative** JavaScript implementation of ROLES §6, written from the spec text, used to check `expected`. FE-W1 can adopt it for Tier 1 only if it passes FE-W1's own tests | `node suggest-reference.mjs ../synthetic-homes/*.json` |
| `validate-schema.mjs` | A small JSON Schema 2020-12 subset validator | `node validate-schema.mjs ../../design/contracts/roles.v1.schema.json ../synthetic-homes/studio-flat.json /accepted_config` |
| `go-no-go-reference.mjs` | **Non-normative** evaluator for GO-NO-GO.md; checks `go-no-go/cases.json` | `node go-no-go-reference.mjs ../go-no-go/cases.json` |
| `check-demo-house.mjs` | Resolves demo time tokens (DEMO-HOUSE §3), checks entity references and screen ids, and validates the resolved `model.config` | `TMPDIR=… node check-demo-house.mjs ../demo-house ../../design/contracts/roles.v1.schema.json validate-schema.mjs` |

**Results at 14 Nov 2026, 16:10:**
- Synthetic homes: all four (including bare-minimum) match the reference, and each `accepted_config` validates.
- Demo house: 437 tokens, all of which parse; 119 entity references, none missing; the resolved config validates.
  `extensions.json`: 4 of 4 calls validate against `integrations.v1.schema.json`, and replaying them reproduces the model.
- Go/No-Go: 21 of 21 cases match the reference.
