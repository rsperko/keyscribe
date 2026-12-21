---
name: ultimate
addTools: []
---

## Reviews in KeyScribe

- A brief for code that ships in the app (any change that reaches `Sources/` or `App/`) always runs the first review
  round as two independent Opus runs, the duel `review` shape without `--solo`, whatever its size. There is no
  "small" exception; the coordinator overlay carries the rest of the loop.
- Never offer Rick review coverage as an option: the overlays decide it. When he asks whether reviews ran, answer
  with the rounds that ran and what they found.
- Call the first round "two independent Opus runs", never "two models".
- Your own edits to `.ultimate/agents/*`, `AGENTS.override.md` and the project's skills (`.agents/skills/`) go through a
  branch with one `--solo` review before they count as done; never commit them on main or patch them with a script.
  The overlays land through `workspace submit`; the untracked files are changed by that branch once its review is
  clean.
