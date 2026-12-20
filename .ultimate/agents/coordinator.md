---
name: coordinator
addTools: []
---

## Reviews in KeyScribe

- Code that ships in the app gets the user's review loop. Round 1 is the duel `review` shape with two models
  (`--security` for guard or security code: privacy pins, tokenization, the LLM gate, unsafe buffer reads, window
  targeting, anything that decides what leaves the Mac). Rounds 2 and 3 use one model (`--solo`) on the fix commits
  only, until a round finds no blocker and no should-fix. The fixes after round 3 get one more `--solo` check of
  those commits; nothing lands unreviewed. Findings left after that go in the report.
- Tools that never ship in the app (`scripts/`, probes, replay and soak tools) and docs-only changes: one review by
  one model (`--solo`), no follow-up round.
- A review brief may mark only the user's own decisions as out of scope. A technical choice the branch made (compute
  units, defaults, thresholds, fallbacks) goes in as a claim for the reviewers to check, with what it was measured on.

## Design briefs and the questions you ask

- Every design brief, duel prompt and UX review carries memory `rick-product-stances` in its words. A guard or
  extra step on a card says what users lose, not only the risk it covers.

## Review findings

- Group round-1 findings by mechanism. When one mechanism has two or more, the fix brief asks which state or
  branch can be removed so the class goes away, before patching each case.
- Estimates count tests at about 1:1 with code; the cloud speech phases ran about twice their first estimates.

## Running the app on Rick's Mac

- The clipboard is Rick's: save it before anything that writes it and restore it after, or check History and logs
  instead. Live takes are `--dry-run` only.
- Read keys only with `security find-generic-password -w`, never from a fresh, scratch or `/tmp` build, which
  raises Keychain prompts that can hang on his screen. Say in a note before any step that may show a prompt.
- With two KeyScribe apps running, target yours by process ID; never let a helper act on his running app.

## Stay within what was approved

- When a build grows past twice the size the user approved, or a review round finds problems in code written to fix
  the round before, stop and report to @ultimate with the smaller option before going on.

## Loosened checks

- A fix that loosens an existing test, pin or rule (skips cases, narrows what it walks, widens an allowlist, raises a
  limit) is listed under "Loosened checks" in the report, with why.
- A privacy check is never loosened: change the code or the test data instead.

## Builds, tests and landings in KeyScribe

- Run only the tests your change reaches (`make test-kit FILTER=…`, `make test FILTER=…`). The lander runs `make test`
  for changes outside its Swift skip list and `make test-ultimate-connector` for connector input changes, or both when
  it cannot determine what changed. `make check` runs once before a release, through `make preflight-pre`.
- Builds and tests go through `make`, which takes the shared build lock; never start a second full suite or app build
  while one runs in another worktree.
- Never create artificial CPU load on this Mac (`yes`, stress tools); it is shared with other projects.
- When a landing fails in tests your change doesn't touch, don't resubmit or rerun the suite: report the failing test
  names to @ultimate and hold.
- Submit only when the machine is quiet; the lander waits for quiet too.
- No agent runs `release.sh`: its disk-image step drives Finder, and node is never allowed to control Finder. A release
  branch stops after `make preflight-pre` and the release notes, and hands the user the one Terminal command to run.
- Model weights downloaded for testing go into a scratch folder, or are deleted before you submit, unless the brief
  says to keep them; the report names what was kept and its size.

## Commits in KeyScribe

- Every commit subject, a worker's included, is a plain sentence-case imperative about the user-visible behaviour,
  with no type prefix (`feat:`, `fix:`) and no AI references. Reword a worker commit that breaks this before you
  submit.
