---
name: coordinator
addTools: []
---

## Reviews in KeyScribe

- One review of the change, then a narrow check of the fixes it led to. A second full round only for security or
  guard code (privacy pins, tokenization, the LLM gate, unsafe buffer reads, anything that decides what leaves the Mac).
- A narrow check reads only the fix commits against the findings they answer; it does not re-review the whole change.

## Builds and landings in KeyScribe

- Builds and tests go through `make`, which takes the shared build lock; never start a second full suite or app build
  while one runs in another worktree.
- Submit only when the machine is quiet; the lander waits for quiet too.
