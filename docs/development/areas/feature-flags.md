# Feature flags

Read before adding, reading, or retiring a feature flag.

## How flags work

Ship in-development features behind an opt-in toggle, exercise them, then roll them out by deleting
the flag. The single source of truth is the **`Feature`** type (`Sources/KeyScribeKit/Features.swift`) —
a struct whose `static let` catalog (listed in `allCases`) is the set of flags;
state lives in the global `settings.toml` `[features]` table as **deviations only** — it stores just
the ids the user turned on, so an absent, unknown, or retired id means **off**. Flags are strictly
opt-in (no per-flag default-on) and appear in every build under **Settings → Advanced → Experimental
features** (the section hides itself when there are no flags).

- **Read a flag (code):** `settings.features.isEnabled(.myFlag)` — `.myFlag` is a real `static let`, so a
  typo won't compile. `Settings` is already threaded through `AppDelegate` → `DictationController`; just gate at
  the seam: `if settings.features.isEnabled(.myFlag) { … }`. **Never branch the pipeline on flag
  identity beyond the single gate** — same rule as modes (`principles.md` §2).
- **Set a flag (tests):** build the state type-safely, no strings —
  `var s = Settings.defaults; s.features.setEnabled(true, for: .myFlag)`, or construct directly with
  `Settings.Features([.myFlag: true])`. Then assert `s.features.isEnabled(.myFlag)` or drive the gated
  code path.
- **Add a flag:** add one `static let` to `Feature` with its `id` (stable, unique snake_case TOML key — never
  rename once shipped; `FeaturesTests.featureIdsAreUnique` guards collisions), `title`, and `summary`, and
  append it to `allCases`. Its toggle in Settings ▸ Advanced renders automatically; no UI code to touch.
- **Roll out / retire:** delete the `static let` and its `allCases` entry, add its id to `Feature.retiredIds`,
  and make the gate unconditional (or delete the dead branch). A retired id left in a user's `settings.toml` is
  dropped on the next write. **Any other id this build does not know is kept:** a newer version, such as a beta,
  may own it, and dropping it would turn that feature off when the user returns. A flag that has shipped in a
  beta is never renamed; retire it and add a new one with a migration, if anything, carrying the choice over.

`allCases` may be empty — that is the normal state once every flag has been rolled out, not a bug.
`Feature` is a **struct** with a
`static let` catalog rather than an enum precisely so that empty state does not read to the compiler as
unreachable code, and so the Experimental features section can hide itself when `allCases` is empty. When you add a flag,
also add per-flag tests — default-off fallback, override persistence, and off-elision.
