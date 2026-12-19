#!/usr/bin/env bash
# Proves that the repo's alint rules block the private name. It builds a
# scratch repo with these rules, adds a line and a file name that carry the
# name, runs the alint engine and expects both rules to fire.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

git clone --quiet --depth 1 https://github.com/zyx1121/plugin "$work/plugin"

repo="$work/repo"
git init --quiet -b main "$repo"
cp -r "$root/.alint" "$repo/"
git -C "$repo" add .alint
git -C "$repo" -c user.name=ci -c user.email=ci@example.com commit --quiet -m base

# Build the word at run time, so this script does not carry it.
word="k$(printf 'ilo')"
mkdir -p "$repo/bin"
echo "socket=/run/${word}.sock" > "$repo/bin/start.sh"
echo "ok" > "$repo/bin/${word}d"
git -C "$repo" add bin
git -C "$repo" -c user.name=ci -c user.email=ci@example.com commit --quiet -m change

set +e
out="$(cd "$repo" && node "$work/plugin/skills/alint/scripts/alint.mjs" --base main~1 --repo . --ci)"
code=$?
set -e
# Print only the rule ids, so a public CI log does not carry the name.
grep -o "title=alint [a-z-]*" <<<"$out" || true

[ "$code" -eq 1 ] || { echo "FAIL: alint exited $code, want 1"; exit 1; }
grep -q "title=alint no-private-name::" <<<"$out" || { echo "FAIL: the line rule did not fire"; exit 1; }
grep -q "title=alint no-private-name-path::" <<<"$out" || { echo "FAIL: the path rule did not fire"; exit 1; }
echo "ok: both rules block the name"
