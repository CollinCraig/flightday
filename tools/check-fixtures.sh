#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tools=fixtures/_tools
schema=contracts/roles.v1.schema.json
node "$tools/suggest-reference.mjs" fixtures/synthetic-homes/*.json
for home in fixtures/synthetic-homes/*.json; do
    node "$tools/validate-schema.mjs" "$schema" "$home" /accepted_config
done
node "$tools/go-no-go-reference.mjs" fixtures/go-no-go/cases.json
node "$tools/check-demo-house.mjs" fixtures/demo-house "$schema" "$tools/validate-schema.mjs"
for schema in contracts/agent-control.*.schema.json; do
    cmp "$schema" "hub/assets/agent-control/${schema##*/}"
done
