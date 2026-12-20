---
name: worker
addTools: []
---

## Commits in KeyScribe

This overrides the Conventional Commits line: the commit subject is a plain sentence-case imperative about the
user-visible behaviour, with no type prefix (`feat:`, `fix:`), and the commit carries no AI references or trailers.
Never add code comments; `make check-diff` rejects them.

## Running the app on Rick's Mac

- The clipboard is Rick's: save it before anything that writes it and restore it after, or check History and logs
  instead. Live takes are `--dry-run` only.
- Read keys only with `security find-generic-password -w`, never from a fresh, scratch or `/tmp` build, which
  raises Keychain prompts that can hang on his screen.
- With two KeyScribe apps running, target yours by process ID; never let a helper act on his running app.
