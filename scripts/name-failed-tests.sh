#!/usr/bin/env bash
set -uo pipefail

log="$(mktemp)"
trap 'rm -f "$log"' EXIT

"$@" 2>&1 | tee "$log"
status="${PIPESTATUS[0]}"
[ "$status" -eq 0 ] && exit 0

issues="$(grep -E ': error: |recorded an issue' "$log" | awk '!seen[$0]++' | cut -c1-200 | tail -n 10)"
names="$(grep -E "^[^ ]+ Test .+ failed after|^Test Case '.+' failed" "$log" | grep -v ' Test run with ' | awk '!seen[$0]++' | cut -c1-160 | tail -n 15)"
if [ -n "$issues$names" ]; then
  echo
  echo "Failures:"
  [ -n "$issues" ] && printf '%s\n' "$issues"
  [ -n "$names" ] && printf '%s\n' "$names"
fi
exit "$status"
