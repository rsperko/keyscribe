# Working in branches

Read before you work as an agent in a branch session: a session with its own git worktree and branch, whose work lands
on `main` through the lander. Helpers (`worker`, `reviewer`) get their own part of these rules from `.pi/agents/`.

## Reviews

- Code that ships in the app gets the full review loop: any diff that reaches `Sources/`, `App/`, `Resources/`,
  `Package.swift` or `Package.resolved`, whatever its size, even when the brief said small, test-only or docs-only.
  - Round 1 is two separate `reviewer` helpers on the same range, neither told what the other found. For guard or
    security code (privacy pins, tokenization, the LLM gate, unsafe buffer reads, window targeting, anything that
    decides what leaves the Mac), tell both to review for security and privacy.
  - Rounds 2 and 3 use one `reviewer` on the fix commits only, until a round finds no blocker (P0) and no should-fix
    (P1).
  - The fixes after round 3 get one more check of those commits by one `reviewer`. Nothing lands unreviewed. Findings
    left after that go in the report.
- Everything else (tests alone, `scripts/`, probes, replay and soak tools, docs, agent instructions): one review by one
  `reviewer`, no follow-up round.
- In reports and on cards, call round 1 "two independent reviews", never "two models": both run on the same model, and
  measurements favoured that over a pair of different models.
- Never offer review coverage as an option: these rules decide it. Asked whether reviews ran, answer with the rounds
  that ran and what they found.
- A review brief may mark only the owner's own decisions as out of scope. A technical choice the branch made (compute
  units, defaults, thresholds, fallbacks) goes in as a claim for the reviewers to check, with what it was measured on.
- Group each round's findings by mechanism. When one mechanism has two or more, the fix brief asks which state or
  branch can be removed so the class goes away, before patching each case.
- A change to agent instructions, skills or any tracked file in `.ultimate/` or `.pi/` goes through a branch with one
  review too, never as an edit in the main checkout. For the files git ignores (`AGENTS.override.md`,
  `.agents/skills/`, skills outside the repo), give the reviewer the proposed diff, and apply it once the review is
  clean.

## Design briefs and questions to the owner

- Every design brief and UX review carries the owner's product stances from the project memory (`memory`): his own words
  quoted as his, the rest as context. They shape new guards and steps; the hard invariants in `AGENTS.md` and existing
  privacy checks stand. A guard or extra step on a card says what users lose, not only the risk it covers.
- The stances shape your picks; they are not the owner's go. A change to what leaves the Mac, or one that can stop a
  setup that works today, needs his answer on a card, even when small: a change made without one broke local servers
  that worked with a blank model name. A fix that restores behaviour the last release documents doesn't need one.
- Before you recommend building a feature, say what the nearest existing one does today and what the new one adds, and
  walk through the owner's real steps with his own settings. An automatic screenshot was once recommended without
  saying that "insert clipboard contents" already attaches images in the Agent mode, and it didn't fit a hold-only
  Agent key.
- Before you hand the owner a command, run that same command with the same settings as far as it goes without his
  screen, and say what that covered. When a rule forbids agents to run it (`release.sh`, a Keychain read), say it
  wasn't run and why.
- What only the owner can paste, send or do goes to `ask_to_do` in the same turn. When he ends one that should have
  produced a result and gives none, ask him in that same turn whether it's done or set aside.
- A decision on one part doesn't stop the others. `ask` ends your turn, so first start what the decision doesn't block
  (a helper, a background test), then ask right away; do first only what nobody but you can do. The stop and hold rules
  below still stop everything.

## What you report

News for the session that started the branch goes there with `tell`. What needs its answer goes as a message to that
session, which wakes it.

- Run `gh release list -L 3` before you say what is released or still waiting: the owner publishes without telling
  anyone. Every 0.x release is marked Pre-release, so `gh release view` without a tag finds none.
- Give figures per model or item; say "all match" only when each one was checked. Keep a cause exactly as uncertain as
  its source: a log line that fits a cause doesn't confirm it.

## Running the app on the owner's Mac

- Run live agent checks only with `OFFSCREEN=1` (`OFFSCREEN=1 make test-agents AGENT=<agent>`). `make verify-agents`
  refuses it for the checks that open windows, so those, and every other window or clipboard check (the clipboard
  marker in `AGENTS.md` too), are the owner's: hand them over with `ask_to_do`, as one exact command. Never start an
  app to find its command-line tool.
- The clipboard is the owner's: save everything on it (every type, not only `pbpaste` text) before anything else writes
  it and restore it after, or check History instead; logs are unreliable here (`AGENTS.md`, Logging).
- Every scripted take (`--agent-take`, `--agent-take-wav`) passes `--dry-run`: it inserts nothing, delivers nothing
  to agents and writes no History, but still sends the transcript to the mode's AI rewrite. Read its printed result.
- A scripted take runs in whichever app watches the support folder it writes to, not the one you launched. Start your
  build with `--config-dir <scratch> --no-input` and pass the same `--config-dir` to the take, unless the brief names
  the owner's dev app. `--config-dir` moves config, modes and history, not the Keychain: your KeyScribeDev shares his
  dev app's keys, so never save, delete or reset a key in it. UI automation targets your app by process ID. Never let a
  helper act on his running app.
- Prefer checks that need no Keychain read, such as local oMLX, its key used only inside a pipe:
  `jq -r '"Authorization: Bearer " + .auth.api_key' ~/.omlx/settings.json | curl -s -H @- http://127.0.0.1:11234/v1/models`.
- A saved key is read only inside a pipe, never alone and never from a fresh, scratch or `/tmp` build, whose prompts
  can hang on the owner's screen (service `com.keyscribe.dev.llm` for KeyScribeDev):
  `security find-generic-password -w -s com.keyscribe.llm -a <key_ref> | sed 's/^/Authorization: Bearer /' | curl -s -H @- <url>`.
  Each read shows a Keychain prompt: ask the owner with `ask` first, naming each item and asking for Allow, not Always
  Allow, and read only after he confirms that he is at the Mac.
- Read each key once per task: pipe it into one long-lived holder process that keeps it in memory only and serves it
  over a socket in a folder with mode `700`. Run every variant and rerun from the holders, and take the key from a
  holder only inside a pipe too, never into a variable or a file. A new read round is only for a key the owner
  replaced. Stop the holders when the task is done.
- Eval cases, harnesses and results live in the worktree (`evals/`), never `/tmp`: the next round and the owner read
  them. Results stay out of git, under an ignored `results/` folder (`evals/rewrite/results/` is the pattern; add the
  ignore line for a new suite).
- Model weights downloaded for testing go into a scratch folder, or are deleted before you submit, unless the brief
  says to keep them; the report names what was kept and its size.
- Never create artificial CPU load on this Mac (`yes`, stress tools); it is shared with other projects.

## Stay within what was approved

- When a build grows past twice the size the owner approved, or a second review round finds a blocker or should-fix in
  the same mechanism's code, stop and put the smaller option to the owner with `ask` before going on. Wording fixes
  carry on.
- Size is lines added plus removed, never net, with code and tests counted separately. Estimates, stop lines and
  reports all count that way: a change of "net 95" against a stop line of 100 had added and removed 171.
- Estimates count tests at about 1:1 with code, and at about 2:1 (tests to code) for agent connectors. The cloud
  speech Settings and docs phases came in at about twice their estimate (`docs/development/cloud-stt-plan.md`, Phases).

## Loosened checks

- A fix that loosens an existing test, pin or rule (skips cases, narrows what it walks, widens an allowlist, raises a
  limit) is listed under "Loosened checks" in the report, with why.
- A privacy check is never loosened: change the code or the test data instead.

## Builds and tests

- Run only the tests your change reaches (`make test-kit FILTER=…`, `make test FILTER=…`). The lander runs the suites
  `scripts/lander-check.sh` picks from the changed paths. Before a release, `make preflight-pre` runs the suite and the
  oldest-Xcode build of `make check`, and `make preflight` its cheat-sheet check.
- Builds and tests go through `make`, which takes the shared build lock; never start a second full suite or app build
  while one runs in another worktree.
- Never wait for the owner's screen to unlock. Since 2026-12-22, `make test` on a locked screen skips the HUD focus
  tests and names them. Submit, and list what only an unlocked screen can prove as not verified. A wait on the owner is
  not your own background work: ask him at once instead of polling or ending with an empty answer.

## Commits and landing

- Commit on your own branch and hand it over with the branch tool `submit`. The lander merges it into `main`, runs the
  project's checks and pushes. Never commit in the main checkout, and never push yourself.
- Every commit subject, a worker's included, is a plain sentence-case imperative about the user-visible behaviour,
  with no type prefix (`feat:`, `fix:`) and no AI references. Reword a worker commit that breaks this before you
  submit.
- Submit only when the machine is quiet.
- As the last step before every `submit`, and before a `conclude` of a branch that won't land, delete the packages Swift
  fetched, in your own worktree and never in the main checkout, once no build or test of yours runs. Swift keeps them as
  git repositories, whose commits count as unlanded work, so the finished branch's worktree would stay behind with
  everything built in it. This applies even if you never built: the setup script puts them into every new worktree. The
  command refuses to run outside a linked worktree:

  ```bash
  (
    cd "$(git rev-parse --show-toplevel)" || exit 1
    if [ "$(git rev-parse --path-format=absolute --git-dir)" = "$(git rev-parse --path-format=absolute --git-common-dir)" ]; then
      echo "Nothing deleted: not a linked worktree" >&2
      exit 1
    fi
    find . -path '*/.build/*' \( -name checkouts -o -name repositories -o -name workspace-state.json \) \
      -prune -exec rm -rf {} +
  )
  ```

  It covers `.build/checkouts`, `.build/repositories` and the copies app and probe builds keep deeper down, with Swift's
  record of them, so that a restored set matches its record. The rest of `.build` can stay: it goes with the worktree.
- When a landing is refused and you must build again, first run `sh -e .ultimate/worktree-setup.sh`, which brings back
  the packages directly in `.build`; app and probe builds fetch theirs again. Delete them again before the next `submit`.
- When a landing fails in tests your change doesn't touch, don't resubmit or rerun the suite: message the failing test
  names to the session that started the branch, and hold.
- **Never change `appcast.xml` in a branch.** Installed copies read it from GitHub's `main`, so pushing a change of it
  publishes an update to every user. The first landing check refuses any difference from `origin/main`
  (`git diff --quiet origin/main HEAD -- appcast.xml`).

## Releases

- Releases don't go through the lander: `scripts/publish.sh`, run by the owner, commits and pushes the feed itself.
- No agent runs `release.sh`: its disk-image step drives Finder, and node is never allowed to control Finder.
- A release branch runs `make preflight-pre` in the main checkout, drafts user-facing release notes, then stops and
  hands the owner the one command to run in Terminal, with `ask_to_do`. Put it in the steps, not in `command`, which
  opens a terminal of the agent app instead of Terminal.
- Before `preflight-pre` starts, tell the owner that his running `KeyScribeDev.app` is about to be replaced, and go on
  without waiting for an answer; when the run ends, tell him to relaunch it. A note with `ask_to_do` (`note: true`)
  does both.
- The owner's `make preflight` reuses the suite's pass only while the main checkout's commit and files stay the same.
  Start `preflight-pre` after the last landing for the release, and again if anything lands.
- `preflight-pre` counts the suite as passed even when a locked screen skipped the focus tests: look for `cancelled` in
  `/tmp/preflight-swifttest.log` and report those tests as not verified.
- While preflight runs in the main checkout, nobody commits or checks out there.
