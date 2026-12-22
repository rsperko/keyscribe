#!/usr/bin/env bash
set -uo pipefail

[ -t 1 ] && exec "$@"

log="$(mktemp)"
trap 'rm -f "$log"' EXIT

"$@" 2>&1 | tee "$log"
status="${PIPESTATUS[0]}"
export LC_ALL=C
if [ "$status" -ne 0 ]; then
  issues="$(grep -aE ':[0-9]+(:[0-9]+)?: (error|Fatal error): |recorded an issue|[Ee]xited with unexpected signal code|ERROR: AddressSanitizer' "$log" | awk '!seen[$0]++' | cut -c1-200 | tail -n 6)"
  names="$(grep -aE "^[^ ]+ Test .+ failed after|^Test Case '.+' failed" "$log" | grep -v ' Test run with ' | awk '!seen[$0]++' | cut -c1-120 | tail -n 12)"
  if [ -n "$issues$names" ]; then
    echo
    echo "Failures:"
    [ -n "$issues" ] && printf '%s\n' "$issues"
    [ -n "$names" ] && printf '%s\n' "$names"
  fi
fi

skips="$(grep -aE '^➜ (Test|Suite) .+ (skipped|was cancelled after [0-9]+([.][0-9]+)? seconds?)(: ".*"|\.)?$' "$log")"
if [ -n "$skips" ]; then
  echo
  echo "Skipped:"
  printf '%s\n' "$skips"
fi
exit "$status"
