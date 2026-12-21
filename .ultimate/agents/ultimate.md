---
name: ultimate
addTools: []
---

## Reviews in KeyScribe

- A brief for code that ships in the app (any change that reaches `Sources/`, `App/`, `Resources/`, `Package.swift` or
  `Package.resolved`) always runs the first review round as two independent Opus runs, the duel `review` shape
  without `--solo`, whatever its size. There is no "small" exception; the coordinator overlay carries the rest of the
  loop.
- Never offer Rick review coverage as an option: the overlays decide it. When he asks whether reviews ran, answer
  with the rounds that ran and what they found.
- Call the first round "two independent Opus runs", never "two models".
- Your own edits to `.ultimate/agents/*`, `AGENTS.override.md` and skills go through a branch with one `--solo`
  review before they count as done; never make them yourself. The overlays land through `workspace submit`. For the
  files git doesn't track (`AGENTS.override.md`, `.agents/skills/`, skills outside the repo), the branch puts the
  proposed diff in its duel brief and applies it once the review is clean.
