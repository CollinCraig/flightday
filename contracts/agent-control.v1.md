# Flight Day agent-control v1 — draft.7

Open contract for third-party agents. Dot is an agent. Read house-state first;
use its stable target keys. The relay queues; the local executor validates live
state and decides. House rules are enforced server-side on every action and Allow.

## Actions and tiers

Low runs when guards pass; quiet hours, sleep or Ask first can escalate it to
medium. Medium requires a person's local tap. Never is refused and audited even
with a tap. No relay route can approve an action: approval exists only locally,
on the house host that runs the agent-control service. Undo inherits the
original tier and guards.

| Action | Tier | Params |
|---|---|---|
| light.set | low | target, on; brightness_pct 1–100, transition_s 0–10; warm only |
| light.scene | low | target from listed warm scenes |
| vacuum.clean_rooms | low | 1–4 distinct live-map room keys |
| vacuum.dock | low | {} |
| vacuum.pause | low | {} |
| note.post | low | key ≤24 [a-z0-9_], text ≤80 plain, show subset briefing/home, until ≤48 h |
| note.clear | low | own key |
| schedule.set_tomorrow_wake | low | time HH:MM, tomorrow only |
| schedule.clear_tomorrow_wake | low | {} |
| comfort.nudge | low | period night/wake/day, unit F/C, delta below |
| house.ping | low | {}; synthetic only in staging |
| thermostat.set_mode | medium | mode heat/cool/off |
| alarm.set_day | medium | day mon…sun, on; repeats weekly |
| goodnight.start | medium | {}; idle, after 19:00 |
| undo | inherited | {}, undoOf own request UUID |

F nudges: ±1/±2, band 66–78, absolute movement ≤2/day and ≤3/7 days per period.
C nudges: ±0.5/±1, band 19–25.5, movement ≤1/day and ≤1.5/7 days. The required
unit must match the house and helper; resulting values must fit helper min/max/step.
Nudges save schedule targets only. Off, holds, shadow and dwell remain authoritative.
Lights accept no colour/Kelvin fields; the executor forces the warmest supported
setting. Wake changes outside ±90 minutes of weekly wake or 04:00–11:00 escalate;
weekly times, bedtime and the master are unavailable. Sleep refuses cleaning;
quiet hours escalate cleaning and bedroom targets. Bedroom confirms are silent
and never shown on bedroom screens or TVs. Notes never appear on Night.

Never includes Off→on, ending holds, security/locks/cameras/sirens/doors, raw services,
administration, arbitrary scripts, master alarm, morning controls and media/notify.
The executor also checks current target keys, expect, state age, quotas, recent
manual changes, enabled/paused state and all action guards. Missing live state fails
closed. Text is plain, control-stripped and secret-filtered; notes reject URLs/handles.
Per-agent caps are 30/hour and 100/day; pending ≤3/agent and ≤1/action. Repeated
refusals pause an agent. These schemas do not replace the policy executor.

## Wire, equality and expiry

Requests require UUID-v4 id, nonce (22–64 base64url characters), issuedAt, expiresAt,
schema, action and params. Optional reason ≤120 is quoted data, never decision or
button copy. agent, product and receivedAt are forbidden in request bodies.
The relay stamps agent.clientId, agent.grantFamily, agent.grantExpiresAt and
receivedAt in the envelope. grantExpiresAt is forbidden in request bodies too.
expect.values has ≤8 scalar entries with paths matching
`^[a-z][a-zA-Z0-9_]*(\.[a-z0-9_]+){1,3}$`, e.g. comfort.targets.night or
lights.sample_lamp.on. Paths must exist in the projection; comparison uses its precision.

Relay validity: |issuedAt − receivedAt| ≤300 seconds and now < expiresAt ≤
receivedAt +10 minutes. Any request lifetime is ≥30 seconds. Send medium/potentially
escalated requests with 10 minutes; medium needs ≥60 seconds left on executor arrival.
There is no five-minute medium cap. The executor re-checks expiry before acting.
Confirm expiresAt equals the request's expiresAt; expired taps return 410 confirm_expired.
Relative times and byte limits require supplementary server checks, not JSON Schema.

Envelope sha256 is lowercase hex SHA-256 of RFC 8785 JCS body bytes. Same id/hash
returns the stored result or a 200 queued receipt with duplicate:true; changed hash
is id_conflict. Nonce reuse within 24 h is nonce_reused. The executor keeps an
8-day durable ledger. Latest result seq wins. Result codes are:

`ok`, `noop`, `unknown_action`, `invalid`, `unknown_target`, `never_tier`, `policy_denied`, `off_sacred`, `manual_hold`, `fresh_air_open`, `quiet_hours`, `launch_active`, `too_early`, `recent_manual`, `state_changed`, `rate_limited`, `quota_exceeded`, `expired`, `id_conflict`, `nonce_reused`, `agents_off`, `agent_disabled`, `paused`, `confirm_denied`, `confirm_expired`, `undo_unavailable`, `ha_unavailable`, `stale_state`.

Optional kid and sig appear together or neither. kid matches
`^[a-z0-9][a-z0-9-]{2,39}$`; sig is exactly 86 unpadded base64url characters.
Ed25519 signs JCS of the result with sig removed and kid retained. Consumers verify
against the published kid/Ed25519/raw-32-byte publicKey list; old keys remain 7 days
through rotation. The relay preserves signatures without verifying them.

## State, scopes and relay

State is one house-level slot: no agent, pending or recent fields. agents.enabled
is the house kill switch. quiet includes until. Comfort carries unit and nudge
{min,max,step,leftToday}; unavailable readings are null. All seven alarm days and
all 15 actions are required; action code is present only for refused. Notes include
by (agent id). Exact enums/lengths are in the schema; lights ≤40, scenes ≤20,
vacuum rooms ≤30 and notes ≤12. Brightness and battery are integers. Identity,
presence, calendars, raw entities, network identifiers and credentials are excluded.

Only scopes: flightday:actions:request, flightday:results:read, flightday:state:read.
OAuth only over MCP or REST: access tokens last 15 minutes; no static bearer.
Grant families expire absolutely at consent +30 days. Refresh tokens rotate,
but rotation never extends the grant deadline. There is no idle expiry. After
expiry, refresh returns 401 reconsent_required; pair again monthly. Refresh reuse
revokes the family. Product
keys, pending approvals, consent and grants are isolated. POST /products/flightday/device/revoke
{"product":"flightday","all":true} revokes all Flight Day families only.
The executor backs off on 429/503 product_disabled and honours Retry-After.

Requests ≤2 KiB, retained until ack at most 24 h; expired requests never delivered.
Results ≤4 KiB, retained 48 h after last seq. State ≤16 KiB, expires exactly 15 min
after asOf. Pull leases last 60 seconds. Relay quotas: 60 requests/hour, 200/day,
2,000 reads/day per family. Product kill refuses writes and permits results reads.

Wrappers follow relay PR #694 (§4.4): resources directly, no data wrapper. Requests
return only {id,status:"queued",duplicate} (202 new, 200 duplicate); no long-poll.
Call flightday_get_results after a short pause. Pull is {items:[…≤50]}, results
write {stored,duplicate,rejected}, state write {stored:true,expiresAt}, results read {results:[…]};
state read returns the snapshot. Unknown/foreign result ids are omitted.

whoami returns {grantId,product,scopes,grantExpiresAt}; the relay-set envelope agent
block also requires grantExpiresAt. It is an RFC 3339 UTC timestamp ending in Z,
exactly consent +30 days. The executor records it per family. Flight Day's own
Agents line warns from 72 hours before expiry, on Home/briefing and in Settings,
never on Night or bedroom screens in quiet hours. At expiry or reconsent_required,
status becomes needs_setup. With expiry unknown, Settings waits for the first
request. Pair again creates a new family; a later relay-stamped expiry clears the
warning. Dismissal lasts 24 hours at most and never past expiry. Agents cannot
create or clear this warning through notes.

## Pairing (draft.6): four-word device approval

An agent connects the Flight Day connector, requests exactly the three Flight Day
scopes, tells the person the four words shown by the relay, and waits. There are
no pairing codes and no automatic approvals. Reconnect monthly on reconsent_required.
Device approval of OAuth consent is separate from local action confirmation:
**no relay route can mark a house action approved**.

Open pairing from Settings on an allowed panel or app, never a TV or Watch.
POST /v1/agent/pair/window uses the hub prefs bearer and {by,agent?}; optional agent
selects a re-pair. Response {expiresAt} opens one ten-minute window; a second tap
extends it to ten minutes. Poll pending every five seconds only while open; stop
on decision or closure. No open window means zero pending polls.

Relay responses follow the merged #694 README's **Device approval API** exactly.
All pairing-body properties are camelCase; error code values remain snake_case.
Pending ids are UUIDs. Pending createdAt/expiresAt use ISO timestamps with exactly
three fractional-second digits and Z, e.g. `2030-01-01T12:00:00.000Z`.

| Device route | Request → response |
|---|---|
| GET /products/flightday/device/pending | {"pending":[{"id":"<uuid>","clientId":"…","scopes":["…"],"fingerprint":"abacus·abdomen·abdominal·abide","createdAt":"<ISO ms Z>","expiresAt":"<ISO ms Z>"}]} |
| POST /products/flightday/device/approve | {pendingId?,clientId,fingerprint} → {"approved":true,"pendingId":"<uuid>"} |
| POST /products/flightday/device/deny | {pendingId} → {"denied":true,"pendingId":"<uuid>"} |

Pending authorizations live ten minutes. At most three requests per client are
allowed in a **rolling hour**. A new request **cancels** the client's earlier
pending or approved request. Approval is single use; approving an already-approved
request returns fingerprint_mismatch. Expired requests are purged.
Browser completion requires an HttpOnly, Secure, SameSite cookie: a request id or
fingerprint alone cannot obtain the OAuth authorization code. whoami returns
grantExpiresAt; the approval response returns no grant family.

Cards show clientId, plain scopes and fingerprint exactly as received in large
monospace. Screen readers read four words. No recasing, translation or rejoining:
the hub submits the canonical fingerprint unchanged with pendingId and clientId
from the selected card, exactly once.

Fingerprint syntax is four lowercase EFF-style words joined by U+00B7 (`·`):
`maple·orbit·lantern·seven`. A word is `[a-z]+(?:-[a-z]+)*`, allowing hyphens
inside EFF words. Pending rejects uppercase, spaces, other separators, or three/
five words. Approve additionally accepts space-separated and hyphen-separated
forms. Hyphen boundaries are resolved against the stored canonical fingerprint,
not guessed by splitting; syntax alone does not prove a matching pending record.
The relay generates the words cryptographically from its EFF word list. Flight Day
ships no word list. Words are displayed for comparison; never store them in audit.

Hub GET /v1/agent/pair supplies the cards. POST /v1/agent/pair/{pendingId}
uses prefs authentication and {decision:"approve"|"deny",name,by}; name is ≤24
plain characters. Local hub responses are {status:"approved",binding:"complete"|
"waiting",agent} or {status:"denied"}, or the standard error body; they are distinct
from the exact relay receipt bodies above.

| Outcome | HTTP / handling |
|---|---|
| Approved | Await the first request from that clientId within ten minutes to bind its relay-stamped family |
| Denied | Nothing paired; stop polling |
| Expired | 410 expired; nothing bound; restart sign-in |
| Words mismatch or already approved | 409 fingerprint_mismatch; nothing newly bound; restart sign-in |
| Multiple matching records, no pendingId | 409 ambiguous; retain separate cards and submit their pendingId |
| Rolling-hour client limit | 429 rate_limited with Retry-After: 3600 |
| Scope outside the three Flight Day scopes | Show Deny only; never send Approve |
| Window closes empty | Show "No sign-in arrived. Nothing was paired." |

Pairing error bodies always include the empty path, with fixed server messages:

| HTTP | Exact error body |
|---|---|
| 410 | {"error":{"code":"expired","message":"The request expired.","path":""}} |
| 409 | {"error":{"code":"fingerprint_mismatch","message":"The request does not match.","path":""}} |
| 409 | {"error":{"code":"ambiguous","message":"Specify pendingId to select one request.","path":""}} |
| 429 | {"error":{"code":"rate_limited","message":"Try again after the retry interval.","path":""}}; Retry-After: 3600 |

Shared error path also permits fixed protocol fields and redacted JSON pointers.
Messages never echo submitted keys, fingerprints or other content.

Registry records include clientId, askFirstUntil and pairedAt. A new agent gets
askFirst:true until approval +48 hours, then follows house tiers. Re-pairing keeps
askFirst and askFirstUntil unchanged, binds the replacement family, and revokes
the old family after binding. A monthly re-pair never restarts the 48-hour period.
Pairing audit events are pair_requested, pair_approved, pair_denied, pair_expired;
rows carry clientId, agent id (or null before binding), by, code and fingerprintHash
(lowercase SHA-256 of canonical fingerprint UTF-8), never fingerprint words.
Mismatches, ambiguity and rate limits are also audited. Approve/deny add logbook
entries. These contract fixtures do not prove polling, UI, logbook or binding
runtime behavior.

## Results, seq and retries (draft.4)

seq is an integer from 0 through 9007199254740991 (2^53−1). The executor starts
at 1, increasing once per request state transition; gaps are allowed. A retry
keeps the same seq. Freeze decidedAt, budget, signature and every result field
once, fsync its JCS bytes to the outbox before posting, and retry those exact bytes.

Result-write batches fail as a whole, storing nothing: 401 device authentication,
413 more than 50 items or size overflow, 422 malformed JSON/envelope schema, or
503 product_disabled with Retry-After. Otherwise return 200
{stored,duplicate,rejected}, including when every item is rejected. Each rejected
entry is exactly {requestId,seq,code}; content is never echoed.

| Incoming result | Outcome |
|---|---|
| No prior result, or higher seq | stored, replaces latest |
| Same seq and JCS hash | duplicate, no change |
| Same seq, different JCS hash | rejected id_conflict |
| Lower seq | rejected seq_stale |
| Foreign, unknown or purged requestId | identical rejected not_found |

Compare-and-store must be atomic per item in D1. Readers see only the highest seq,
with kid/sig unchanged. stored and duplicate count as delivered; delete those
outbox entries. For id_conflict or seq_stale, stop posting for that request,
audit and raise integration status error; never bump seq to force a retry through.
Drop outbox entries after 48 hours. The portable runner supplies a sequential
reference model and failure vectors; it does not establish D1 concurrency safety.

## Device requests (relay.v1)

Device routes are `/products/<product>/device/...`; the path selects the product
and its registered public key. There is no device-id header. Send
`content-type: application/json`, use HTTPS and do not follow redirects.
Exactly three authentication headers are defined:

| Header | Wire value |
|---|---|
| x-device-timestamp | Unix seconds, exactly 10 digits; within ±300 seconds of relay time |
| x-device-nonce | 22–100 base64url characters; single use, stored for 600 seconds |
| x-device-signature | Ed25519 signature, unpadded base64url (86 characters) |

Sign these five UTF-8 lines joined with `\n`, with no trailing newline:

1. Uppercase METHOD.
2. PATH+QUERY exactly as sent, e.g. `/products/flightday/device/pull?limit=50`.
3. The timestamp header value.
4. The nonce header value.
5. Lowercase SHA-256 hex of the **raw body bytes**; empty body or GET uses zero bytes.

This hash is independent of JCS. Do not parse, reserialize, sort or normalize the
body before hashing; query bytes and order must also remain unchanged.
A reused nonce returns 401 replayed_nonce. Other authentication failures return
401 invalid_device_signature or device_not_configured without detail. Messages
never echo submitted content. These are relay errors, not executor result codes.

Generate a production Ed25519 private key with
`openssl genpkey -algorithm ED25519`. Keep the PKCS#8 PEM at mode 0600 in a
0700 folder outside every repository. The public key is the raw 32-byte Ed25519
key encoded in base64 or base64url, not a PEM or SPKI document.

Registration is separate from pairing: the relay owner provisions Worker secret
`DEVICE_PUBLIC_KEYS`, a product-to-public-key JSON map with separate entries for
`morrowdock` and `flightday`. Once registered, the device signs the pending, approve
and deny routes below. Pairing does not register a device key.
Device authentication is separate from agent OAuth and optional result signing.

The `fixtures/agent-control/device-requests/` vectors contain a **public test-only
throwaway PKCS#8 private key** and raw public key. Never register or deploy that key.
The fixed method/path/timestamp/nonce/body, expected signed string and expected
signature let relay and executor implementations check identical bytes. Fixtures
exercise raw-vs-JCS body differences, GET's zero-byte hash, clock boundaries,
nonce reuse, invalid headers, query changes, padding and redirect refusal. No
network calls or real credentials are involved.

## Errors

Errors are {error:{code,message,path?}}, with a plain message that never echoes
submitted content. Relay codes: unauthorized, scope_denied, stale, not_found,
id_conflict, nonce_reused, too_large, invalid, reserved_field, secret_like, expired,
clock_skew, rate_limited, product_disabled, replayed_nonce, invalid_device_signature,
device_not_configured, reconsent_required (401), fingerprint_mismatch (409),
ambiguous (409). Pairing uses expired (410), rate_limited (429, Retry-After).
429/503 include Retry-After.
Error path is optional. It is a fixed protocol field name or a redacted JSON
pointer: replace every unchecked key/index with exactly one of `<key>`, `<index>`,
`<redacted>`. Example: `/verification/<key>`. No raw submitted keys or indices may
appear, even when syntactically pointer-safe. Message never echoes submitted content.
The closed fixed-field segment vocabulary (also valid as a bare field name) is:

`schema`, `id`, `nonce`, `issuedAt`, `expiresAt`, `action`, `params`, `expect`, `stateAsOf`, `values`, `reason`, `undoOf`, `synthetic`, `target`, `on`, `brightness_pct`, `transition_s`, `rooms`, `key`, `text`, `show`, `until`, `time`, `period`, `delta`, `unit`, `mode`, `day`, `requestId`, `seq`, `status`, `code`, `message`, `tier`, `decidedAt`, `confirm`, `changes`, `undo`, `confirmedBy`, `budget`, `sig`, `kid`, `results`, `ids`, `product`, `all`, `grantId`, `body`, `agent`, `clientId`, `grantFamily`, `grantExpiresAt`, `receivedAt`, `sha256`, `verification`, `decision`, `pendingId`, `by`, `fingerprint`, `fingerprintHash`, `createdAt`, `name`, `binding`, `askFirstUntil`, `pairedAt`, `scopes`, `grantFamilies`, `enabled`, `askFirst`, `pausedUntil`.

The empty pointer denotes the whole document. No other placeholder is accepted.
Consumers test error codes and safe placeholders, never require submitted input
in path or message. The runner can check absence using receiver-side
context.untrustedErrorInputs; this context is never part of a wire body.

Local confirms return {result}, or 404 not_found / 409 state_changed /
410 confirm_expired; 401 unauthorized and 429 rate_limited apply to all local routes.
Legacy and v3 by screen ids are accepted syntactically; authorization is local.

Run `node tools/test-agent-control-contract.mjs` (executor layer) and append --relay
for relay expectations. The runner exports canonicalize, jcsSha256, validateContract
and runFixtures, with no new dependencies. manifest.json is portable to other test
runtimes. Injection vectors serve both layers with separate expectedByStage fields.
The validator implements the 2020-12 subset used here; production may use strict AJV.
Contract checks are separate from executor, UI, signature-key and release acceptance.

## Draft.7 changelog — 14 November 2026 (AGX-9)

- Local audit only: action rows require boolean `logbook` (false also when no logbook
  was attempted); delivery codes add `seq_stale` and `not_found`. Pairing codes add
  `request_replaced`, `not_found`, `invalid`, `unauthorized`, `reconsent_required`,
  `relay_backoff`, `relay_unavailable`, `relay_refused` and `relay_invalid`.
  Pairing revoke attempts use `pair_requested` with the fixed outcome code; no words,
  reasons or other free text are stored. All audit objects remain closed.
- Relay-facing: `agent.grantFamily` = relay grant family id = the `grantId` used by
  `whoami` and `device/revoke`. The field name is unchanged. It is exactly 36
  lowercase UUID characters matching `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`.
- Once a replacement family is active, persist the old families for signed
  `device/revoke {grantId}` delivery. Disable them locally immediately. Validate
  each UUID before sending; malformed ids are refused and audited. Failed revokes
  stay queued durably, are audited and retry with backoff and Retry-After, without
  restoring old local access.


