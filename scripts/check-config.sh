#!/usr/bin/env bash
# Checks the config schema: it must be a valid JSON Schema, every file in
# examples/ must pass it, and every file in test/invalid/ must fail it.
set -euo pipefail
cd "$(dirname "$0")/.."

check() { pipx run --quiet check-jsonschema==0.33.0 "$@"; }

check --check-metaschema schema/config.v1.schema.json
check --schemafile schema/config.v1.schema.json examples/*.json

failed=0
for file in test/invalid/*.json; do
  if check --schemafile schema/config.v1.schema.json "$file" >/dev/null 2>&1; then
    echo "FAIL: $file passed the schema, but it must fail"
    failed=1
  else
    echo "ok: $file fails the schema"
  fi
done
exit "$failed"
