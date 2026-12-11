#!/usr/bin/env bash
# Writes the Stream Deck example plugin as one .streamDeckPlugin file that Stream Deck installs on double-click:
# the plugin folder with its runtime dependencies installed, zipped with the folder at the top. Building it needs
# npm and network access to the npm registry; installing it needs neither, nor Elgato's CLI. The source folder is
# never touched: dependencies are installed into a staging copy. OUT names the file to write.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN="com.keyscribe.dictation.sdPlugin"
SOURCE="$ROOT/docs/examples/stream-deck/$PLUGIN"
OUT="${OUT:-$ROOT/.build/stream-deck/com.keyscribe.dictation.streamDeckPlugin}"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
if [ -d "$OUT" ]; then
  echo "package-stream-deck-example: OUT names a folder ($OUT); give it the file's own name, ending in .streamDeckPlugin" >&2
  exit 2
fi

if ! command -v npm >/dev/null 2>&1; then
  echo "package-stream-deck-example: npm was not found; building the file needs npm (installing it does not)" >&2
  exit 2
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
rsync -a --exclude node_modules --exclude .gitignore "$SOURCE/" "$STAGE/$PLUGIN/"
BOUND=(perl -e 'alarm 300; exec @ARGV or die "$ARGV[0]: $!\n"')
if command -v timeout >/dev/null 2>&1; then BOUND=(timeout 300); elif command -v gtimeout >/dev/null 2>&1; then BOUND=(gtimeout 300); fi
(cd "$STAGE/$PLUGIN" && "${BOUND[@]}" npm install --omit=dev --no-package-lock --no-audit --no-fund --loglevel=error)

mkdir -p "$(dirname "$OUT")"
(cd "$STAGE" && ditto -c -k --norsrc --noextattr --noacl --keepParent "$PLUGIN" "$STAGE/plugin.zip")
mv -f "$STAGE/plugin.zip" "$OUT"
echo "package-stream-deck-example: wrote $OUT"
