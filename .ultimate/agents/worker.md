---
name: worker
addTools: []
---

## Commits in KeyScribe

This overrides the Conventional Commits line: the commit subject is a plain sentence-case imperative about the
user-visible behaviour, with no type prefix (`feat:`, `fix:`), and the commit carries no AI references or trailers.
Never add code comments; `make check-diff` rejects them.

## Running the app on Rick's Mac

- The clipboard is Rick's: save everything on it (every type, not only `pbpaste` text) before anything writes it
  and restore it after, or check History instead; logs are unreliable here (AGENTS.md, Logging).
- Every scripted take (`--agent-take`, `--agent-take-wav`) passes `--dry-run`: it inserts, sends and records
  nothing, but still runs the mode's AI rewrite.
- A scripted take runs in whichever app watches the support folder it writes to, not the one you launched. Start your
  build with `--config-dir <scratch> --no-input` and pass the same `--config-dir` to the take, unless the brief names
  his dev app. UI automation targets your app by process ID. Never let a helper act on his running app.
- Prefer checks that need no raw key: the app's Test Connection, or oMLX's key in `~/.omlx/settings.json`. When a
  saved key is needed, read it with `security find-generic-password -w -s com.keyscribe.llm -a <key_ref>`
  (`com.keyscribe.dev.llm` for KeyScribeDev) straight into the command that uses it, never printed, and never from
  a fresh, scratch or `/tmp` build, whose prompts can hang on his screen. That read can still show a Keychain prompt:
  unless your brief says Rick expects it, report BLOCKED naming each item instead.
