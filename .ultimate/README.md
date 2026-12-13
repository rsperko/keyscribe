# Ultimate setup for KeyScribe

- **Worktree setup** (`worktree-setup.sh`): every branch works in its own git worktree with its own
  `.build`. That way no branch's build waits on the SwiftPM lock in another checkout. The script uses APFS
  copy-on-write to clone the source checkout's fetched dependencies (`repositories`, `checkouts`,
  `artifacts`), so `swift test` starts without refetching anything. Compiling still starts cold.
- **Lander**: runs `make test` (20-minute limit; a change to KeyScribeKit rebuilds the whole app first, which under load takes most of that) before fast-forwarding `main`. It never pushes.
