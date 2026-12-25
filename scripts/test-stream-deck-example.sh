#!/usr/bin/env bash
# Runs the Stream Deck example plugin's behavior tests (Tests/StreamDeckExample/*.test.mjs) with Node's own
# test runner against the modules the example ships. They need no Stream Deck, no npm install and no running
# app. Exits 2 before any test when Node is missing or older than the plugin's own minimum, so an incompatible
# Node is never reported as a test failure. Swift builds and tests never need Node.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -n "${KEYSCRIBE_OWN_TEMP_HELD:-}" ] || KEYSCRIBE_OWN_TEMP_HELD=1 exec "$ROOT/scripts/own-temp.py" "$ROOT/scripts/test-stream-deck-example.sh" "$@"
MIN_VERSION="20.5.1"
NODE="${NODE:-$(command -v node || true)}"

if [ -z "$NODE" ]; then
  echo "test-stream-deck-example: node was not found (set NODE=/path/to/node); the tests need $MIN_VERSION or later" >&2
  exit 2
fi
VERSION="$("$NODE" --version 2>/dev/null | sed 's/^v//' || true)"
if [ -z "$VERSION" ] || [ "$(printf '%s\n%s\n' "$MIN_VERSION" "$VERSION" | sort -V | head -1)" != "$MIN_VERSION" ]; then
  echo "test-stream-deck-example: node ${VERSION:-unknown} is older than the required $MIN_VERSION" >&2
  exit 2
fi
echo "test-stream-deck-example: node $VERSION"

cd "$ROOT"
timeout 120 "$NODE" --test Tests/StreamDeckExample/*.test.mjs
