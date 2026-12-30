---
description: What a KeyScribe review checks, and how it groups findings.
---
## Reviews in KeyScribe

- Hold the range against the hard invariants and the pipeline footguns in `AGENTS.md`, and against the area guide in
  `docs/development/areas/` for the code it touches. For docs, that guide is `writing-docs.md`.
- **Report the class, not the instance.** For each finding, name the mechanism, check its other orderings and inputs,
  and report them together. A fix must cover every site of its pattern: grep for the ones it left.
- When findings sit in code added to fix the last round's, lead with that and recommend the design change rather than
  another narrow fix. Suggest a fix shape only after asking whether the state it patches can be removed.
- Only the owner's own decisions are out of scope. A technical choice the branch made (compute units, defaults,
  thresholds, fallbacks) is a claim to check against what it was measured on.
- Report every existing test, pin or rule the range loosens (skips cases, narrows what it walks, widens an allowlist,
  raises a limit) that your task doesn't list with a reason. A loosened privacy check is always a finding.
- A regression test must reproduce the failing window itself: no reload before the retry, no loosened timing, no
  fixture that sidesteps the bug.
- When your task asks for security and privacy, look hardest at the privacy pins, tokenization, the LLM gate, unsafe
  buffer reads, window targeting, and anything that decides what leaves the Mac.
