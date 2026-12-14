---
name: coordinator
addTools: []
---

## Reviews in KeyScribe

- Size the review to what ships:
  - Tools that never ship in the app (`scripts/`, probes, replay and soak tools): one review by one model, no
    follow-up round.
  - Other code: one review by one model (`--solo`), then a narrow check of the fixes it led to.
  - Two blind runs only for guard or security code (privacy pins, tokenization, the LLM gate, unsafe buffer reads,
    anything that decides what leaves the Mac), or when the user names two models.
- A narrow check reads only the fix commits against the findings they answer; it does not re-review the whole change.
- Never loop reviews "until clean". Findings left after the narrow check go in the report, not into another round.

## Loosened checks

- A fix that loosens an existing test, pin or rule (skips cases, narrows what it walks, widens an allowlist, raises a
  limit) is listed under "Loosened checks" in the report, with why.
- A privacy check is never loosened: change the code or the test data instead.

## Builds, tests and landings in KeyScribe

- Run only the tests your change reaches (`make test-kit FILTER=…`, `make test FILTER=…`). The lander runs the full
  `make test`; `make check` runs once before a release, through `make preflight-pre`.
- Builds and tests go through `make`, which takes the shared build lock; never start a second full suite or app build
  while one runs in another worktree.
- Never create artificial CPU load on this Mac (`yes`, stress tools); it is shared with other projects.
- When a landing fails in tests your change doesn't touch, don't resubmit or rerun the suite: report the failing test
  names to @ultimate and hold.
- Submit only when the machine is quiet; the lander waits for quiet too.
