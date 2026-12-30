#!/usr/bin/env bash
set -eu

base=${ULTIMATE_LANDER_BASE:-}
swift=false
connector=false
reason='paths outside the Swift skip list'

if [ -z "$base" ]; then
  swift=true
  connector=true
  reason='landing base is unset'
else
  paths=$(mktemp)
  trap 'rm -f "$paths"' EXIT
  if base_commit=$(git rev-parse --verify --end-of-options "$base^{commit}") &&
    git diff --name-only -z --no-renames "$base_commit" HEAD -- > "$paths"; then
    while IFS= read -r -d '' path; do
      case "$path" in
        docs/cheat_sheet.md) swift=true ;;
        appcast.xml|docs/*) ;;
        *) swift=true ;;
      esac
      case "$path" in
        Sources/KeyScribe/Resources/UltimateConnector/*|Sources/KeyScribe/Resources/PageConnector/*|Sources/KeyScribe/Resources/RoamPlugin/*|Tests/UltimateConnector/*|Tests/RoamPlugin/*|Tests/AgentConformance/*|scripts/test-ultimate-connector.sh|scripts/test-roam-plugin.sh|scripts/lander-check.sh|Makefile)
          connector=true
          ;;
      esac
    done < "$paths"
    if $connector; then
      reason='page connector inputs changed (outside the Swift skip list)'
    elif ! $swift; then
      reason='no changes outside the Swift skip list'
    fi
  else
    swift=true
    connector=true
    reason='landing base or diff could not be resolved'
  fi
fi

checks=()
if $swift; then checks+=(test); fi
if $connector; then checks+=(test-ultimate-connector test-roam-plugin); fi

if [ "${#checks[@]}" -eq 0 ]; then
  printf 'lander-check: skipping both suites (%s)\n' "$reason"
  exit 0
fi
printf 'lander-check: running make targets %s (%s)\n' "${checks[*]}" "$reason"
status=0
for check in "${checks[@]}"; do
  make "$check" || status=$?
done
exit "$status"
