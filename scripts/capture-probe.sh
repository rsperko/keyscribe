#!/usr/bin/env bash
#
# capture-probe.sh — run the app's --capture-probe the way Microphone permission needs it, then judge it.
#
# Run from a terminal, the probe's Microphone access is the terminal's, not the app's. So this opens a
# new instance of the app through LaunchServices, beside any copy already running, with a throwaway
# config folder, waits for it, prints its report, and exits:
#   0  clean: no ring, writer, or oversize drops, no CoreAudio overloads, in-memory samples match the WAV
#   1  suspect: a drop or overload counter is non-zero, or the in-memory samples differ from the WAV
#   2  not measured: no Microphone access, bring-up failed, no report, or the probe timed out
# Glitch counts and SINAD are printed but not judged: they mean something only over a known tone.
#
# Usage:
#   ./scripts/capture-probe.sh                  probe KeyScribeDev.app, building it first when it is missing
#                                               or a source is newer than its binary (make capture-probe)
#   ./scripts/capture-probe.sh --app <path>     probe this app as it is, without building (preflight)
#   ./scripts/capture-probe.sh --seconds <n>    record for n seconds (default 5)

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

APP=""; PROBE_SECONDS=5
while [ $# -gt 0 ]; do
  case "$1" in
    --app) [ -n "${2:-}" ] || { echo "--app takes a path" >&2; exit 2; }; APP="$2"; shift ;;
    --seconds) PROBE_SECONDS="${2:-}"; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done
case "$PROBE_SECONDS" in ''|*[!0-9]*) echo "--seconds takes a whole number" >&2; exit 2 ;; esac
PROBE_SECONDS=$((10#$PROBE_SECONDS))
[ "$PROBE_SECONDS" -gt 0 ] || { echo "--seconds must be at least 1" >&2; exit 2; }
command -v timeout >/dev/null || { echo "capture-probe: NOT MEASURED — needs timeout (brew install coreutils)."; exit 2; }

if [ -z "$APP" ]; then
  APP="$ROOT/KeyScribeDev.app"
  EXE="$APP/Contents/MacOS/KeyScribe"
  if [ ! -x "$EXE" ] || [ -n "$(cd "$ROOT" && find Sources Resources App Package.swift Package.resolved make-app.sh \
      scripts/prepare-xcode-project.sh -newer "$EXE" -not -path 'App/KeyScribe.xcodeproj/*' -print -quit 2>/dev/null)" ]; then
    echo "capture-probe: KeyScribeDev.app is missing or older than the sources; building it"
    KEYSCRIBE_VARIANT=dev KEYSCRIBE_APP_OUTPUT="$APP" "$ROOT/make-app.sh" \
      || { echo "capture-probe: NOT MEASURED — the build failed."; exit 2; }
    if ps -axo command= | EXE="$EXE" awk 'index($0, ENVIRON["EXE"]) == 1 { found = 1 } END { exit !found }'; then
      echo "capture-probe: the KeyScribeDev.app already running from this folder keeps its old build until you relaunch it."
    fi
  fi
fi
[ -d "$APP" ] || { echo "capture-probe: NOT MEASURED — $APP not found."; exit 2; }
NAME="$(basename "$APP" .app)"

WORK="$(mktemp -d /tmp/keyscribe-capture-probe.XXXXXX)" || { echo "capture-probe: NOT MEASURED — could not make a temporary folder."; exit 2; }
trap 'pkill -f -- "--config-dir $WORK/config" 2>/dev/null; rm -rf "$WORK"' EXIT
LOG="$WORK/stdout.log"
mkdir -p "$WORK/config"
LIMIT=$((PROBE_SECONDS + 60))

echo "capture-probe: opening $NAME for ${PROBE_SECONDS}s on the default input (the mic indicator lights meanwhile)"
timeout --foreground "$LIMIT" open -W -n --stdout "$LOG" --stderr "$WORK/stderr.log" "$APP" \
  --args --config-dir "$WORK/config" --capture-probe --seconds "$PROBE_SECONDS"
status=$?
cat "$LOG" "$WORK/stderr.log" 2>/dev/null

counter() { sed -nE "s/^ *$1 *: *([0-9]+).*/\1/p" "$LOG" 2>/dev/null | head -1; }
ring="$(counter "ring dropped")"; overloads="$(counter "CoreAudio overloads")"
writer="$(counter "writer dropped")"; oversize="$(counter "oversize dropped")"

echo
if grep -q "microphone permission is not granted" "$LOG" 2>/dev/null; then
  echo "capture-probe: NOT MEASURED — $NAME has no Microphone access. Turn it on in System Settings › Privacy &"
  echo "  Security › Microphone (if $NAME is not listed, open it and dictate once so macOS asks), then run this again."
  exit 2
elif [ "$status" = 124 ]; then
  echo "capture-probe: NOT MEASURED — the probe did not finish within ${LIMIT}s."
  exit 2
elif [ -z "$ring" ] || [ -z "$overloads" ] || [ -z "$writer" ] || [ -z "$oversize" ]; then
  echo "capture-probe: NOT MEASURED — the probe printed no drop counters (bring-up failed or the app did not start)."
  exit 2
elif ! grep -qE "^ *in-memory samples *: *[0-9]+ == WAV" "$LOG"; then
  echo "capture-probe: SUSPECT — the in-memory samples transcription uses do not match the WAV."
  exit 1
elif [ "$ring$overloads$writer$oversize" != "0000" ]; then
  echo "capture-probe: SUSPECT — dropped audio or CoreAudio overloads (ring $ring, overloads $overloads, writer $writer, oversize $oversize)."
  exit 1
fi
echo "capture-probe: CLEAN — in-memory samples match the WAV; no ring, writer, or oversize drops and no CoreAudio overloads."
grep -qE "^ *verdict *: SUSPECT" "$LOG" && echo "  The app's own SUSPECT verdict counts glitches, which mean something only over a known tone, so this does not judge them."
exit 0
