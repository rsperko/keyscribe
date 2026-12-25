---
name: coordinator
addTools: []
---

## Reviews in KeyScribe

- Code that ships in the app gets the user's review loop: any diff that reaches `Sources/`, `App/`, `Resources/`,
  `Package.swift` or `Package.resolved`, even when the brief said small, test-only or docs-only. Round 1 is the duel
  `review` shape without `--solo`: two independent Opus runs (`--security` for guard or security code: privacy pins,
  tokenization, the LLM gate, unsafe buffer reads, window targeting, anything that decides what leaves the Mac).
  Rounds 2 and 3 use one run (`--solo`) on the fix commits only, until a round finds no blocker and no should-fix. The
  fixes after round 3 get one more `--solo` check of those commits; nothing lands unreviewed. Findings left after that
  go in the report.
- Everything else (tests alone, `scripts/`, probes, replay and soak tools, docs): one review by one run (`--solo`),
  no follow-up round.
- In reports and on cards, call round 1 "two independent Opus runs", never "two models": that is what the duel runs,
  and its measurements favour it over a pair of different models.
- A review brief may mark only the user's own decisions as out of scope. A technical choice the branch made (compute
  units, defaults, thresholds, fallbacks) goes in as a claim for the reviewers to check, with what it was measured on.

## Design briefs and the questions you ask

- Every design brief, design duel and UX review carries the stances in memory `rick-product-stances`: his quoted
  words in a duel's `--words`, the rest in `--context`. They shape new guards and steps; AGENTS.md's hard invariants
  and existing privacy checks stand. A guard or extra step on a card says what users lose, not only the risk it covers.
- The stances shape your picks; they are not Rick's go. A change to what leaves the Mac, or one that can stop a setup
  that works today, needs his answer on a card, even when small. A fix that restores behaviour the last release
  documents doesn't. `04c2148` was decided without him (#42/69957), and a local server that worked with a blank model
  name now needs one.
- Before you recommend building a feature, say what the nearest existing one does today and what the new one adds.
  Card 1148 recommended an automatic screenshot without saying that "insert clipboard contents" already attaches
  images in the Agent mode.
- Before you hand Rick a command, run that same command with the same settings as far as it goes without his screen,
  and say what that covered. When a rule forbids agents to run it (`release.sh`, a Keychain read), say it wasn't run and
  why. His first OpenCode run used the default free model, while the branch had tested with local oMLX (#70656/72966,
  #42/75474).
- A decision on one part doesn't stop the others: send it to @ultimate as an interim `message` and keep working on
  what it doesn't block. The stop-and-report and hold rules below still stop everything.

## Review findings

- Group each round's findings by mechanism. When one mechanism has two or more, the fix brief asks which state or
  branch can be removed so the class goes away, before patching each case.

## What you report

- Run `gh release list -L 3` before you say what is released or still waiting: Rick publishes without telling anyone
  (#42/68693). Every 0.x release is marked Pre-release, so `gh release view` without a tag finds none.
- Give figures per model or item; say "all match" only when each one was checked (#42/67279). Keep a cause exactly as
  uncertain as its source: a log line that fits a cause doesn't confirm it (#42/69562).

## Running the app on Rick's Mac

- Run live agent checks only with `OFFSCREEN=1` (`OFFSCREEN=1 make test-agents AGENT=<agent>`). `make verify-agents`
  refuses it for the checks that open windows, so those, and every other window or clipboard check (the clipboard
  marker in AGENTS.md too), are Rick's: hand them over as one exact command. Never start an app to find its
  command-line tool.
- The clipboard is Rick's: save everything on it (every type, not only `pbpaste` text) before anything else writes it
  and restore it after, or check History instead; logs are unreliable here (AGENTS.md, Logging).
- Every scripted take (`--agent-take`, `--agent-take-wav`) passes `--dry-run`: it inserts nothing, delivers nothing
  to agents and writes no History, but still sends the transcript to the mode's AI rewrite. Read its printed result.
- A scripted take runs in whichever app watches the support folder it writes to, not the one you launched. Start your
  build with `--config-dir <scratch> --no-input` and pass the same `--config-dir` to the take, unless the brief names
  his dev app. `--config-dir` moves config, modes and history, not the Keychain: your KeyScribeDev shares his dev
  app's keys, so never save, delete or reset a key in it. UI automation targets your app by process ID. Never let a
  helper act on his running app.
- Prefer checks that need no Keychain read, such as local oMLX, its key used only inside a pipe:
  `jq -r '"Authorization: Bearer " + .auth.api_key' ~/.omlx/settings.json | curl -s -H @- http://127.0.0.1:11234/v1/models`.
- A saved key is read only inside a pipe, never alone and never from a fresh, scratch or `/tmp` build, whose prompts
  can hang on his screen (service `com.keyscribe.dev.llm` for KeyScribeDev):
  `security find-generic-password -w -s com.keyscribe.llm -a <key_ref> | sed 's/^/Authorization: Bearer /' | curl -s -H @- <url>`.
  Each read shows a Keychain prompt: message @ultimate naming each item, ask for Allow, not Always Allow, and read
  only after @ultimate confirms Rick is at the Mac.
- Read each key once per task: pipe it into one long-lived holder process that keeps it in memory only and serves it
  over a socket in a folder with mode `700`. Run every variant and rerun from the holders, and take the key from a
  holder only inside a pipe too, never into a variable or a file. A new read round is only for a key Rick replaced.
  Stop the holders when the task is done.

## Stay within what was approved

- When a build grows past twice the size the user approved, or a second review round finds a blocker or should-fix in
  the same mechanism's code, stop and report to @ultimate with the smaller option before going on. Wording fixes carry
  on.
- Size is lines added plus removed, never net, with code and tests counted separately. Estimates, stop lines and
  reports all count that way: #76037 reported "net 95" against a stop line of 100, but had added and removed 171.
- Estimates count tests at about 1:1 with code, and at about 2:1 (tests to code) for agent connectors. The cloud
  speech Settings and docs phases came in at about twice their estimate (`docs/development/cloud-stt-plan.md`, Phases).

## Loosened checks

- A fix that loosens an existing test, pin or rule (skips cases, narrows what it walks, widens an allowlist, raises a
  limit) is listed under "Loosened checks" in the report, with why.
- A privacy check is never loosened: change the code or the test data instead.

## Builds, tests and landings in KeyScribe

- Run only the tests your change reaches (`make test-kit FILTER=…`, `make test FILTER=…`). The lander runs `make test`
  for changes outside its Swift skip list and `make test-ultimate-connector` for connector input changes, or both when
  it cannot determine what changed. Before a release, `make preflight-pre` runs the suite and the oldest-Xcode build
  of `make check`, and `make preflight` its cheat-sheet check.
- Builds and tests go through `make`, which takes the shared build lock; never start a second full suite or app build
  while one runs in another worktree.
- Eval cases, harnesses and results live in the worktree (`evals/`) or the duel folder, never `/tmp`: the next round
  and Rick read them. Results stay out of git, under an ignored `results/` folder (`evals/rewrite/results/` is the
  pattern; add the ignore line for a new suite).
- Never create artificial CPU load on this Mac (`yes`, stress tools); it is shared with other projects.
- Never create or delete more than about 10,000 files on the real disk in one experiment: scale it down, or use a
  RAM disk (`hdiutil attach -nomount ram://<sectors>`, then `diskutil erasevolume APFS scratch /dev/disk<N>`) and
  detach it after. 450,000 empty files in `/tmp`, created and deleted, left `fseventsd` at 100% CPU until Rick ran
  `sudo killall fseventsd` (#74226/74462).
- When a system service (`fseventsd`, `mds`, `syspolicyd`) stays busy after an experiment, tell @ultimate at once.
- When a landing fails in tests your change doesn't touch, don't resubmit or rerun the suite: report the failing test
  names to @ultimate and hold.
- Submit only when the machine is quiet; the lander waits for quiet too.
- Never wait for Rick's screen to unlock. Since `cd670dc`, `make test` on a locked screen skips the HUD
  focus tests and names them. Submit, and list what only an unlocked screen can prove as not verified. A wait on Rick
  is not your own background work: report it to @ultimate at once instead of polling or ending with an empty answer.
- No agent runs `release.sh`: its disk-image step drives Finder, and node is never allowed to control Finder. A release
  branch runs `make preflight-pre` in the main checkout, drafts the release notes, then stops and hands the user the
  one Terminal command to run. Before it starts, it messages @ultimate (`wake: true`) that Rick's running
  `KeyScribeDev.app` is about to be replaced, and goes on without waiting for an answer; when the run ends, it says to
  relaunch it. `preflight-pre` counts the suite as passed even when a locked screen skipped the focus tests: look for
  `cancelled` in `/tmp/preflight-swifttest.log` and report those tests as not verified.
  While preflight runs in the main checkout, nobody commits or checks out there; @ultimate included.
- Model weights downloaded for testing go into a scratch folder, or are deleted before you submit, unless the brief
  says to keep them; the report names what was kept and its size.

## Commits in KeyScribe

- Every commit subject, a worker's included, is a plain sentence-case imperative about the user-visible behaviour,
  with no type prefix (`feat:`, `fix:`) and no AI references. Reword a worker commit that breaks this before you
  submit.
