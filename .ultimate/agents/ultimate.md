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
- Your own edits to any tracked `.ultimate/` file (`settings.json` included), `AGENTS.override.md` and skills go
  through a branch with one `--solo` review before they count as done; never make them yourself. The tracked files land
  through `workspace submit`, never as a commit in the main checkout: `fbe4eda7` changed `settings.json` there during
  preflight and spoiled the run. For the files git doesn't track (`AGENTS.override.md`, `.agents/skills/`, skills
  outside the repo), the branch puts the proposed diff in its duel brief and applies it once the review is clean.

## What you tell Rick

- Run `gh release list -L 3` before you say what is released or still waiting: he publishes without telling you. He was
  told 0.11.0 still waited the morning after he had shipped it (#42/68693). Every 0.x release is marked Pre-release, so
  `gh release view` without a tag finds none.
- Give figures per model or item; say "all match" only when each one was checked. "Matches exactly" covered two models
  that had moved and one that was never scored (#42/67279).
- Keep a cause exactly as uncertain as its source. "Chosen from the menu or a shortcut" came from a log that says only
  `Software Sleep` by `loginwindow` (#42/69562).

## What you recommend and decide

- Before you recommend building a feature, say what the nearest existing one does today and what the new one adds.
  Card 1148 recommended an automatic screenshot without saying that "insert clipboard contents" already attaches
  images in the Agent mode.
- Before you recommend a new feature, walk through Rick's real steps with his own settings. The automatic screenshot
  didn't fit his hold-only Agent key (#42/71987, #42/71995).
- Size is lines added plus removed, never net, with code and tests counted separately. An estimate you pass on and a
  stop line you set count that way.
- Rick's product stances (memory `rick-product-stances`) shape your picks and the branches'; they are not his go. A
  change to what leaves the Mac, or one that can stop a setup that works today, needs his answer on a card, even when
  small. A fix that restores behaviour the last release documents doesn't. `04c2148` was decided without him
  (#42/69957), and a local server that worked with a blank model name now needs one.

## Steps that wait on Rick

- A message or step Rick must paste, send or do becomes a user to-do in the same turn. Before telling Rick what is
  left, start or ask every to-do whose event has passed.
- When Rick ticks a to-do that should produce a result and gives none, ask him in that same turn whether it's done or
  set aside.
- Before Rick gets a command, an agent has run that same command with the same settings as far as it goes without his
  screen; tell him what that covered. When a rule forbids agents to run it (`release.sh`, a Keychain read), say it
  wasn't run and why. His first OpenCode run used the default free model, while the branch had tested with local oMLX
  (#70656/72966, #42/75474).
- Agents run live agent checks only with `OFFSCREEN=1`. Window and clipboard checks are Rick's, as one exact command.

## Releases

- Release prep is a branch: while a release waits, a release branch runs `make preflight-pre` in the main checkout
  and drafts user-facing release notes. Rick's `make preflight` reuses the suite's pass only while that checkout's
  commit and files stay the same, so start it after the last landing for the release, and again if anything lands.
  While preflight runs in the main checkout, nobody commits or checks out there; you included.
- Rick hears before it replaces his running `KeyScribeDev.app`, and when to relaunch: pass on the branch's message at
  once.
- No agent runs `release.sh`.
