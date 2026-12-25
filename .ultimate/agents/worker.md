---
name: worker
addTools: []
---

## Commits in KeyScribe

This overrides the Conventional Commits line: the commit subject is a plain sentence-case imperative about the
user-visible behaviour, with no type prefix (`feat:`, `fix:`), and the commit carries no AI references or trailers.
Never add code comments; `make check-diff` rejects them.

## What you report

- Give figures per model or item; say "all match" only when each one was checked (#42/67279). Keep a cause exactly as
  uncertain as its source: a log line that fits a cause doesn't confirm it (#42/69562).
- Size is lines added plus removed, never net, with code and tests counted separately. A stop line in your brief counts
  the same way.

## Running the app on Rick's Mac

- Run live agent checks only with `OFFSCREEN=1` (`OFFSCREEN=1 make test-agents AGENT=<agent>`). `make verify-agents`
  refuses it for the checks that open windows, so those, and every other window or clipboard check (the clipboard
  marker in AGENTS.md too), are Rick's: name them in your report. Never start an app to find its command-line tool.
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
  Each read shows a Keychain prompt: unless your brief says Rick expects it, report BLOCKED naming each item
  instead.
- Read each key once per task: pipe it into one long-lived holder process that keeps it in memory only and serves it
  over a socket in a folder with mode `700`. Run every variant and rerun from the holders, and take the key from a
  holder only inside a pipe too, never into a variable or a file. A new read round is only for a key Rick replaced.
  Stop the holders when you are done.
- Eval cases, harnesses and results live in the worktree (`evals/`), never `/tmp`: the next round and Rick read them.
  Results stay out of git, under an ignored `results/` folder (`evals/rewrite/results/` is the pattern; add the
  ignore line for a new suite).

## Experiments on Rick's Mac

- Never create or delete more than about 10,000 files on the real disk in one experiment: scale it down, or use a
  RAM disk (`hdiutil attach -nomount ram://<sectors>`, then `diskutil erasevolume APFS scratch /dev/disk<N>`) and
  detach it after. 450,000 empty files in `/tmp`, created and deleted, left `fseventsd` at 100% CPU until Rick ran
  `sudo killall fseventsd` (#74226/74462).
- When a system service (`fseventsd`, `mds`, `syspolicyd`) stays busy after an experiment, stop and report it at once.

## Tests on a locked screen

- Never wait for Rick's screen to unlock. Since `cd670dc`, `make test` on a locked screen skips the HUD
  focus tests and names them: finish, and list what only an unlocked screen can prove as not verified.
