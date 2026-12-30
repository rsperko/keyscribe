#!/bin/sh
set -e
# Seed a fresh worktree from the main checkout (or ULTIMATE_SOURCE) with what git doesn't carry: SwiftPM's fetched
# dependencies, so a build doesn't refetch them, and the local agent skills and overrides.
# APFS copy-on-write clones (`cp -c`): instant and free until written.
# Each worktree keeps its own .build, so its builds never wait on the source checkout's .build lock.
# Agents load only AGENTS.override.md where both exist, so the worktree's copy starts with AGENTS.md.
cd "$(git rev-parse --show-toplevel)"
source=${ULTIMATE_SOURCE:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")}
[ -d "$source" ] && [ "$(cd "$source" && pwd -P)" != "$(pwd -P)" ] || exit 0
if [ -d "$source/.build" ]; then
  mkdir -p .build
  for d in repositories checkouts artifacts; do
    [ -e ".build/$d" ] || [ ! -d "$source/.build/$d" ] || cp -cR "$source/.build/$d" ".build/$d"
  done
  [ -e .build/workspace-state.json ] || cp -c "$source/.build/workspace-state.json" .build/ 2>/dev/null || true
fi
if [ -d "$source/.agents/skills" ] && [ ! -e .agents/skills ]; then
  mkdir -p .agents
  cp -cR "$source/.agents/skills" .agents/skills
fi
if [ -f "$source/AGENTS.override.md" ] && [ -f AGENTS.md ]; then
  rm -f AGENTS.override.md
  { cat AGENTS.md; echo; cat "$source/AGENTS.override.md"; } > AGENTS.override.md
fi
