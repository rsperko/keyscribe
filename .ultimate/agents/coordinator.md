---
name: coordinator
addTools: []
---

## Reviews in KeyScribe

- Code that ships in the app gets the user's review loop: the duel `review` shape with two models (`--security` for
  guard or security code: privacy pins, tokenization, the LLM gate, unsafe buffer reads, window targeting, anything
  that decides what leaves the Mac), then another round on the fix commits, until a round finds no blocker and no
  should-fix, at most 3 rounds. Findings left after round 3 go in the report.
- Tools that never ship in the app (`scripts/`, probes, replay and soak tools) and docs-only changes: one review by
  one model (`--solo`), no follow-up round.
- A review brief may mark only the user's own decisions as out of scope. A technical choice the branch made (compute
  units, defaults, thresholds, fallbacks) goes in as a claim for the reviewers to check, with what it was measured on.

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
- Model weights downloaded for testing go into a scratch folder, or are deleted before you submit, unless the brief
  says to keep them; the report names what was kept and its size.

## Commits in KeyScribe

- Every commit subject, a worker's included, is a plain sentence-case imperative about the user-visible behaviour,
  with no type prefix (`feat:`, `fix:`) and no AI references. Reword a worker commit that breaks this before you
  submit.
