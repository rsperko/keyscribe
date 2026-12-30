# Ultimate setup for KeyScribe

Branches run in Ultimate for Pi Roam. How they work is in `docs/development/areas/working-in-branches.md`, and what
their helpers are told is in `.pi/agents/`. Worktree setup and landing are set in the project's settings there;
`settings.json`, `app-icon.png` and `refs-ignore` here are kept for the older Ultimate app only.

- **Worktree setup** (`worktree-setup.sh`): every branch works in its own git worktree with its own
  `.build`. The script uses APFS copy-on-write to clone the main checkout's fetched dependencies (`repositories`,
  `checkouts`, `artifacts`), so a build starts without refetching anything. Compiling still starts cold, and builds in
  all worktrees take turns on one lock (`scripts/build-lock.py`). It also brings over what git ignores and agents need:
  the skills in `.agents/skills`, and `AGENTS.override.md`. Pi loads only that file where both exist, so the worktree's
  copy holds `AGENTS.md` followed by the main checkout's overrides; run the script again after changing either.
- **Landing**: the lander merges the branch, runs these checks on the merged result, moves `main` and pushes it to
  `origin`.
  1. A guard refuses any difference in `appcast.xml` from `origin/main`
     (`git diff --quiet origin/main HEAD -- appcast.xml`). Installed copies read that file from GitHub's `main`, so
     pushing a change of it publishes an update to every user. Releases don't go through the lander:
     `scripts/publish.sh`, run by the owner, commits and pushes the feed itself.
  2. `scripts/lander-check.sh`, with `ULTIMATE_LANDER_BASE=HEAD^1`, picks the suites from the changed paths:
     - `make test`, unless every change is in `appcast.xml` or `docs/` (`docs/cheat_sheet.md` still counts);
     - `make test-ultimate-connector`, when the Ultimate connector, its tests, the agent conformance files or the
       scripts that run them changed;
     - both, when it cannot tell what changed.
