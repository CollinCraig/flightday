# Agent-control fixtures

All examples are fictional. manifest.json declares the fixed clock, schema, expected error substring and optional receiver-side context for every document. valid/ and invalid/ contain wire documents only. Runtime bounds failures can be schema-valid; they must fail validateContract with the declared reason. Injection text is intentionally valid untrusted text; the Off scenario expects off_sacred. UI copy isolation requires later executor/UI acceptance tests.

Relay schema definition selectors use relay#<name> in the manifest and #/$defs/<name> in JSON Schema.

Run `node tools/test-agent-control-contract.mjs` from the app directory. No HA or relay is contacted.

## Shared prompt-injection set

prompt-injection/ is reusable by BOTH the relay write path and executor tests.
The manifest identifies request vs projection schema and expected structural or
contextual refusal. Note text and scene names containing instructions remain plain
untrusted data; params cannot smuggle instructions as new fields or invalid keys.
The reason pair exercises a legal medium request and an Off→on refusal. The relay
must accept structurally legal text; only the executor can decide live policy.
These vectors do not prove rendered-copy isolation; later UI tests must verify it.

Relay-owned agent.clientId, agent.grantFamily and receivedAt never belong to request
bodies. Dedicated reserved-agent/product/receivedAt fixtures verify rejection.

Injection cases include expectedByStage.relay and expectedByStage.executor. In particular, the relay accepts the structurally legal Off request; only the executor refuses it with off_sacred. The scene-name vector is a device-published state body, not an action-request body. Consumers must select the declared schema and stage expectations.

## Settled revision

Use --relay for relay-layer expectations; the default is executor. expectationLayer and expectedByStage mark live-state refusals that a relay cannot decide, including medium requests with less than sixty seconds left. Confirm results carry context.requestExpiresAt outside the wire body; the checker compares deadlines exactly. Nudge context supplies house/helper unit, range, step and cumulative movement. The original overlength scene-name injection remains intact and now expects a length refusal; scene-name-short exercises accepted untrusted display text. Unit, expect-path and kid injection vectors cover the new fields. Envelope fixtures include reordered keys with the same JCS hash and a deliberately wrong digest.

## relay.v1 device-request vectors (PUBLIC TEST KEY)

`device-requests/` includes a deliberately published, throwaway Ed25519 PKCS#8 key
and raw 32-byte public key. Every copy is labelled testOnly. Never register, deploy
or use it as a credential. The fixture key is intentionally public; production
keys belong outside repositories with 0600 file / 0700 folder permissions.

The fixed expected signedString, signature and bodySha256 are independent of JCS.
post-raw-body preserves whitespace, property order and a literal JSON escape;
body-canonicalized must fail with the original signature. get-empty-body includes
the query in the signed path and hashes zero bytes. These auth-only bodies are
not requests to execute and are reusable by both relay and executor test suites.
`device-request-auth` selects the runner's dependency-free crypto checks; contexts
supply relay time, configured-key state and nonce-store state, never wire fields.

## Draft.4 result-write batches

result-batches/ contains wire batch bodies (or a malformed raw JSON string) with
receiver-side latest/request ownership and expected response in manifest context.
Both runner layers check preflight failures store nothing, 200 all-rejected
responses, retries, conflicts, stale seq, and identical not_found for foreign,
unknown and purged ids. The exported applyResultBatch is a sequential reference
model; production must use atomic per-item D1 compare-and-store. It does not prove
concurrency or durable outbox behavior. Rejected entries contain only requestId,
seq and code. Sequence boundary fixtures cover 0, 2^53−1, −1 and 2^53.

Monthly grant vectors require relay-owned UTC grantExpiresAt in whoami and envelope metadata, reject attempts to stamp it in action bodies, and verify an unchanged consent +30-day deadline after rotation. context.consentAt is receiver-only; no consent timestamp is invented in wire documents.

## Draft.5 device approval

Pairing-code definitions and vectors are removed. Device-auth POST vectors now
sign /products/flightday/device/approve with the same public test-only key;
raw-byte and invalid-signature expectations are preserved.

relay#pending is a closed {pending:[…]} response containing camelCase entries. Pending fingerprints have exactly four
lowercase middle-dot-separated words; EFF-style words may contain hyphens. Approve
also accepts spaces/hyphens and is compared against the stored canonical string.
Hub request/response, approval/error-state, hash-only audit and registry fixtures
are included. Unknown-scope pending entries remain displayable with Deny only.
Receiver context marks the initial +48-hour ask-first window and checks re-pairing
preserves both askFirst and askFirstUntil. Draft.6 bodies match the merged relay #694 README (Device approval API) as supplied
by the coordinator; no UI or relay deployment is exercised.

## Draft.6 exact pairing receipts

Pending is wrapped, UUID ids and millisecond UTC timestamps are required, and approved/denied responses contain only the boolean flag plus pendingId. relay#pairingError pins all four fixed code/message/empty-path bodies; transport context checks HTTP status and Retry-After: 3600. Unwrapped arrays, extra receipt/entry fields, nonempty pairing error paths and messages echoing synthetic input are rejected. The already-approved case uses the same fingerprint_mismatch body.

## Draft.7 audit and grant identity

362 fixtures run in both classifications. Audit cases exercise required boolean
logbook, each new delivery/pairing code, and rejection of private words/reasons.
Envelope cases accept a lowercase relay UUID and reject legacy, uppercase and
overlength grant families. Existing 332 cases retain their classifications.
