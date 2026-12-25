# Ultimate setup for KeyScribe

- **Worktree setup** (`worktree-setup.sh`): every branch works in its own git worktree with its own
  `.build`. The script uses APFS copy-on-write to clone the source checkout's fetched dependencies (`repositories`,
  `checkouts`, `artifacts`), so a build starts without refetching anything. Compiling still starts cold, and builds in
  all worktrees take turns on one lock (`scripts/build-lock.py`).
- **Lander** (`lander` in `settings.json`): waits up to `quietWait` seconds for a quiet Mac, then runs
  `scripts/lander-check.sh` on the merged result, within the check's `timeout`. If it passes, the lander fast-forwards
  `main` and pushes it to `origin`. The script picks the suites from the changed paths:
  - `make test`, unless every change is in `appcast.xml` or `docs/` (`docs/cheat_sheet.md` still counts);
  - `make test-ultimate-connector`, when the Ultimate connector, its tests, the agent conformance files or the
    scripts that run them changed;
  - both, when it cannot tell what changed.
