#!/usr/bin/env bash
# Runs the Pi Roam plugin's behavior tests (Tests/RoamPlugin/*.test.ts) with Node's own test runner against the exact
# files the app packages and installs, with Pi Roam's packages stubbed. Exits 2 before any test when Node is missing or
# older than the first version that runs TypeScript directly. Swift builds and tests never need Node.
# With PI_ROAM_PACKAGE set to an installed @earendil-works/pi-roam folder, it also type-checks the plugin against that
# version's plugin interface, reading the folder only. The type checker comes from TYPESCRIPT, a folder with typescript,
# @types/node and @types/react installed (npm install --prefix <folder> typescript @types/node @types/react).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -n "${KEYSCRIBE_OWN_TEMP_HELD:-}" ] || KEYSCRIBE_OWN_TEMP_HELD=1 exec "$ROOT/scripts/own-temp.py" "$ROOT/scripts/test-roam-plugin.sh" "$@"

MIN_VERSION="22.18.0"
NODE="${NODE:-$(command -v node || true)}"
if [ -z "$NODE" ]; then
  echo "test-roam-plugin: node was not found (set NODE=/path/to/node); the tests need $MIN_VERSION or later" >&2
  exit 2
fi
VERSION="$("$NODE" --version 2>/dev/null | sed 's/^v//' || true)"
if [ -z "$VERSION" ] || [ "$(printf '%s\n%s\n' "$MIN_VERSION" "$VERSION" | sort -V | head -1)" != "$MIN_VERSION" ]; then
  echo "test-roam-plugin: node ${VERSION:-unknown} is older than the validated $MIN_VERSION" >&2
  exit 2
fi
echo "test-roam-plugin: node $VERSION"

cd "$ROOT"
timeout 300 "$NODE" --test Tests/RoamPlugin/*.test.ts

if [ -n "${PI_ROAM_PACKAGE:-}" ]; then
  : "${TYPESCRIPT:?set TYPESCRIPT to a folder with typescript, @types/node and @types/react installed}"
  CHECK="$(mktemp -d "${TMPDIR:-/tmp}/ks-roam-check.XXXXXX")"
  trap 'rm -rf "$CHECK"' EXIT
  "$NODE" Tests/AgentConformance/lib/layout.ts RoamPlugin "$CHECK/plugin"
  "$NODE" Tests/RoamPlugin/e2e/types.ts "$CHECK" "$PI_ROAM_PACKAGE" "$TYPESCRIPT"
  timeout 180 "$NODE" "$TYPESCRIPT/node_modules/typescript/bin/tsc" -p "$CHECK/tsconfig.json"
  echo "test-roam-plugin: the plugin fits $("$NODE" -p 'JSON.parse(require("fs").readFileSync(process.argv[1] + "/package.json")).version' "$PI_ROAM_PACKAGE")'s interface"
fi
