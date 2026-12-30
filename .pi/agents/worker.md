---
description: Commit style, reporting and limits on the owner's Mac for KeyScribe.
---
## Commits in KeyScribe

The commit subject is a plain sentence-case imperative about the user-visible behaviour, with no type prefix (`feat:`,
`fix:`), and the commit carries no AI references or trailers. Never add code comments; `make check-diff` rejects them.

## What you report

- Give figures per model or item; say "all match" only when each one was checked. Keep a cause exactly as uncertain as
  its source: a log line that fits a cause doesn't confirm it.
- Size is lines added plus removed, never net, with code and tests counted separately. A stop line in your brief counts
  the same way.
- List every check you loosened (a test, pin or rule that now skips, allows or tolerates more), with why. Never loosen
  a privacy check: change the code or the test data instead.

## Running the app on the owner's Mac

Never act on the owner's running app, and never save, delete or reset a key: your KeyScribeDev shares his dev app's.
Before you start or automate an app, run a live agent check or a scripted take, write the clipboard, read a saved key
or build an eval, read "Running the app on the owner's Mac" in `docs/development/areas/working-in-branches.md` and
follow it. Two things differ for you, since you can't ask the owner:

- Window and clipboard checks are the owner's: name them in your report.
- A read of a saved key shows a Keychain prompt. Unless your brief says the owner expects it, report BLOCKED naming
  each item instead.

## Tests

- Run only the tests your change reaches (`make test-kit FILTER=…`, `make test FILTER=…`), always through `make`.
- Never wait for the owner's screen to unlock. `make test` on a locked screen skips the HUD focus tests and names
  them: finish, and list what only an unlocked screen can prove as not verified.
