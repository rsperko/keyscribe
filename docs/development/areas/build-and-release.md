# Build, variants, and release

Read before changing the package layout, the Xcode app definition, signing, build variants, `make-app.sh`, `release.sh`, or the release gate.

## Package layout

Top-level SwiftPM (`Package.swift`): `Sources/KeyScribeKit` (pure) + `Sources/KeyScribe` (app) +
`Tests/KeyScribeKitTests` (pure-logic) + `Tests/KeyScribeTests` (app-target via
`@testable import KeyScribeApp`, for OS-edge regression through DI seams). **The app's code is the
`KeyScribeApp` library target** (module `KeyScribeApp`, path `Sources/KeyScribe`), exported alongside
`KeyScribeKit` as a **library product** so a downstream build through a standard Xcode project links
one product and inherits every dependency — and its pins — transitively, instead of re-declaring them
in a second place that silently drifts. `Sources/KeyScribeMain/main.swift` is the only file in the
`KeyScribe` **executable** target and is also the entry file every Xcode app target compiles. Keep the app
target's public surface minimal — only what `main.swift` and a downstream entry file must call; everything
else stays `internal`. Grep `^public` in `Sources/KeyScribe` before adding one.

## The Sparkle gate

**The Sparkle gate is a per-target compilation condition, not `canImport`:** `Package.swift` depends on
Sparkle unconditionally (so its pin lives in the one `Package.resolved`) but only `KeyScribeSparkle` links
it, and only the public app target in `App/project.yml` links that, setting
`SWIFT_ACTIVE_COMPILATION_CONDITIONS=KEYSCRIBE_SPARKLE` so `main.swift`'s `#if KEYSCRIBE_SPARKLE` block
constructs the updater. `canImport(KeyScribeSparkle)` would read true for the dev target too once the
public target's module sits in shared DerivedData (measured), so do not "simplify" it to that. Apps are
built through **the shared Xcode app definition**: `App/template.yml` (XcodeGen) holds the
`KeyScribeAppBase` target template — functional resources, package wiring, `Resources/Info.plist` with
`$(...)` substitution, and a post-build phase that runs `scripts/collect-licenses.sh` over the packages
pinned in the project's lockfile (never the bare checkouts directory, so a stale checkout cannot ship its
notice) — and `App/project.yml` includes it and adds this repo's thin targets, `KeyScribeDev` and `KeyScribe`,
each listing `Sources/KeyScribeMain` and `Resources/AppIcon.icns` as its own sources so a downstream target
can list its own entry file and icon instead (two icons at one output path collide). Paths the build needs at build time go through the `KEYSCRIBE_ROOT` setting (XcodeGen rewrites
source paths for an including spec but copies settings verbatim). `scripts/prepare-xcode-project.sh` checks the toolchain,
runs `xcodegen`, **seeds the generated project's lockfile from the root `Package.resolved` on every build**
(`-disableAutomaticPackageResolution` rejects a lockfile that violates the manifest but silently keeps one
that drifted inside a `from:` range, so the copy is the real guard; a downstream passes its own lockfile
with `--lockfile`, and the script fails unless every upstream pin matches it), and prints the version settings
(`MARKETING_VERSION` from `git describe`, `CURRENT_PROJECT_VERSION` from the commit count,
`KEYSCRIBE_SCM_REVISION`; `KEYSCRIBE_VERSION`/`KEYSCRIBE_BUILD`/`KEYSCRIBE_SCM_REVISION` env override them
for a mirror whose git history is not this repo's), plus `KEYSCRIBE_FLUIDAUDIO_REVISION`, upstream's FluidAudio
pin, which the spoken-audio report names (`Info.plist` `FluidAudioRevision`). A build that did not pass it gets it
from the build's own lockfile in the template's post-build phase (`scripts/stamp-dependency-revisions.sh`), on every
build, so an incremental build after a pin bump never keeps an earlier stamp; it reads "unknown" only when that
lockfile has no FluidAudio pin. `./make-app.sh` builds the **dev** target with the
stable self-signed cert (**`KeyScribe Local`**) for persistent TCC, else ad-hoc; it **ignores**
`KEYSCRIBE_SIGN_ID` / `CODESIGN_IDENTITY` for dev (those are the release Developer ID identity, so an
`.envrc` for `release.sh` never leaks into dev). When `TOOLCHAINS` is unset, `make-app.sh` names
the newest mounted MetalToolchain cryptex under `/private/var/run/com.apple.security.cryptexd/mnt/` in `TOOLCHAINS`
before it prepares the project, so MLX's Metal shaders compile. It does so even when `xcrun -sdk macosx metal
--version` answers: that can succeed while compiling a shader fails with "missing Metal Toolchain" (a background
session that cannot query the GUI-session MobileAsset daemon, and a sandboxed shell on 2026-11-21), which is what
`prepare-xcode-project.sh`'s compile probe checks. `release.sh` archives and exports the public target;
Xcode signs Sparkle's helpers, the framework, the binary, and the bundle inside-out with hardened runtime
itself, so there is no re-sign block. **A downstream distribution `include:`s the template and adds its
own target** with its own identity, signing, entry file (`main.swift` that sets `delegate.updater`), and
export options — it never edits upstream source. A downstream that adds agent integrations builds one
`AgentIntegrations` value (start from `.builtIn`, append its own) and passes that same value to both
`DevCLI.handleFlags(agentIntegrations:)` and `AppDelegate(agentIntegrations:)`; passing it to only one makes the dev
probes and the app disagree about which terminals exist. An app that owns agent conversations itself is an
`AgentHostIntegration` appended to `hosts`: its kind and a factory for an `AgentHost`, which makes no
call until the user turns it on and answers unsupported for every capability its own API lacks. A host whose
conversations have ids people say sets `addresses` to an `AgentNativeAddress` (`voice-commands.md`). A host runs its
command line through the public `HostCLI.run`. A route's `open`, `place`, `front`, and `check` only
read: they run on every plan, every in-front read, and every probe, so anything that changes a terminal or
multiplexer belongs in the `PaneCommand`s `open` returns. A surface only the agent's own process can select
declares a `FocusDefinition` (its environment keys and the argv that focuses it) and has `open` return
`.select(.connector(id))`; installing writes it into both connectors, which run it themselves. A terminal whose
processes carry their own surface id or link is a `KeyedSurfaceRoute` value (a URL to open, or a command whose
`FocusWalk` confirms the result, run against the instance socket the terminal process itself listens on,
`TerminalFacts.listeningSockets`), not a new
type. Each tool's adapter lives in its own `Integrations/<Tool>/` folder, and `RouteConformance.problems` must
come back empty for every route a build registers (a route that opens a process not its own, reads or confirms
a front it could not read, or needs a special start to come forward fails it). Check a new route live with `--route-probe <pid>` (the
open plan and places for one agent; add `--read-places` to run its place script and place sources too) and
`--front-probe` (what reads as in front). A route's pane title read (`titleRead`, used to join a Codex conversation
to its terminal) is checked with `--title-probe`, which lists each running agent process with the title read for it.
Check an agent integration end to end, without speaking, with a development build's own binary while that app
runs (the dev build, or a downstream target that sets `KEYSCRIBE_DEVELOPMENT_TOOLS: YES`, which a build handed out
leaves `NO`, since any process of the user's can ask for a take and nothing ties the request to a person; a downstream
build takes it only in a mode that sends to agents, the dev build in any mode): `--agent-take "<text>"` makes a real take in the first Agent mode (or `--mode <name>`) that hears exactly
`<text>`, and `--agent-take-wav <file>` makes one from a recorded or generated clip, so the take's speech model
runs on it (corpus clips, or accents made with `say -v` or the voices corpus). Only the microphone, and for text the
speech model, are replaced; the press, delivery, receipts, History and the reply are the real path. It exits zero
only when the take published a successful result and, in an Agent mode, its agent was sent the message; a held
or queued message is not delivered yet. `--dry-run` stops the take before its output and prints the mode, engine,
destination and text instead, in any mode, and `--engine <id>` picks the speech model for one take; that is the
live check for speech-model and pipeline changes (`stt-engines.md`, *Checking a change live*). A request whose command has stopped waiting, or that was left over when
the app started, is dropped, never taken. Full from-source build, prerequisites, and signing live
in **`BUILD.md`**.

## Usage seam

The app ships no usage collector and no path that stores or sends usage (AGENTS.md, no telemetry). A downstream
build that wants usage counts sets `delegate.usage` to its own `UsageSink` in its entry file before `app.run()`,
as it sets `delegate.updater`; a sink set after launch is never read. Nil, the default, builds no events at all.

- **What an event carries.** `UsageEvent` (`Sources/KeyScribeKit/Usage.swift`) is one `take` per pressed take, sent
  from `DictationController.finish`, the tail every take ends through (cancels included; a press the chord grace
  dropped is no take), plus follow-ups for the same take id: an agent receipt that arrives after the take, until it
  settles, a voice command's late result, and the result of a choice clicked in the HUD, reported for the take
  that asked it (`VoiceCommandOutput`; a choice answered by voice is its own take). The take id is
  random and is not the history entry's id. Besides the outcome, timings, rewrite, and insertion, a take carries how
  it was started (the press style and whether the key is a modifier, a chord, or a mouse button, nil for a take no
  key started), why its mode was chosen (`ModeChoiceReason`), the input's transport (built in, USB, Bluetooth, or
  other), and for an agent take the kind of agent it went to. Events hold closed enums, numbers, and `ConfigRef`s.
  A recording limit reports a skipped rewrite only when one was due. Sent or queued Agent dictation
  with a skipped or failed rewrite reports local fallback; the delivery result is separate.
  They never hold transcripts, audio, selected text, text fingerprints, error messages, device names, or the app
  dictated into. `SourceInvariantsTests` pins the event files (`Usage.swift`, `UsageSettings.swift`,
  `UsageSpokenReply.swift`) to one string, the id inside `ConfigRef.Origin.builtIn`, and `UsageTests` walks every
  case of every event for text.
- **The settings snapshot.** `UsageSettings` is sent at launch and after each change to the settings or the
  config files, from a task deferred off the write path (`AppDelegate.reportSettings`): at launch and after a
  change to a file, the task that already rebuilds the config; after a change in Settings, a task of its own,
  started only when a sink is set. It is sent only when it differs from the last one sent, so a save that changes
  nothing a snapshot holds sends nothing. It holds booleans, enums, and `ConfigRef`s: whether
  history is on and its days (only a value Settings offers, `HistoryRetention.presetDays`; a number typed into
  the file is nil), the feature flags that are on, whether spoken replies are on and shown as text, their voice and
  service, the agent hosts by kind, and trigger keys by press style and key kind. Every count is a bucket (0, 1–5,
  6–20, over 20), never a number: custom modes, enabled built-in modes, enabled modes with a rewrite, and of those
  the ones with redaction and the ones that send context, connections, dictionary words, replacements, and shared
  vocabularies. A setting whose value is a path or a name never enters it.
- **Spoken replies.** One `spokenReply` per agent reply, under a random reply id, sent when its fate is settled
  (`SpokenResultOutput`): played, interrupted, failed, shown as text, or not read with a closed reason. A repeat
  or a read of the whole reply is not a new reply; a notice, a refusal, or an answer to a spoken question is not a
  reply. A heard reply carries who started reading it, its voice and the voice route (an enum from the compute
  units the natural voice runs on, `KokoroVoice.usageRoute`) when the natural voice read it, why the macOS voice
  took over (`SpokenFallback`), whether its summary failed so the notice saying so was read or shown instead (false on a reply not read), the render
  time of its first audio, the time from the reply arriving to its first sound, and the empty step result check
  mapped from `SpokenStepCheck` with its zero share rounded to hundredths. The speaker keeps what happened in a
  `SpokenReading`, which keeps the first reader and the first fallback and ignores anything after the reading
  ended, in whatever order its events arrive; a sentence's check counts once it plays, or once the fallback it
  caused starts. Replies are read whole, so the macOS voice takes over from the start; a takeover partway comes
  only from sentence-at-a-time speech, which answers use. Sounded Wrong (clicked or spoken) and Render Again send
  `spokenReplyFollowUp` with the same reply id through `SpokenReplyDiagnostics.keep` and `renderAgain`. The link
  from a History entry to its reply id lives in memory, so a reply heard before the app last started gets no
  follow-up.
- **Built in or custom, decided by the build.** A `ConfigRef`'s `origin` is `.builtIn(id)` only for something this
  build ships, and `.custom` for anything a user made, so a name someone chose never reaches a sink. "Ships" means
  the catalogs the build compiled, through each one's swap seam, so a downstream lineup reports its own entries and
  nothing of the public one. Only `ConfigRef`'s own public initializers decide: the one that takes an origin is
  internal to KeyScribeKit, so the app cannot make a built-in reference itself.
  - a mode is built in when it is a system mode, or when its id is in `ModeStore.starterModes()` and its `seedId`
    equals that id. A copy or duplicate drops `seedId`, and `seedId` alone comes from the user's file, so neither
    counts by itself;
  - a connection is the service it matches in the compiled `AIServiceCatalog.all` through
    `ConnectionPreset.matching`, and `.custom` for the catalog's custom entry, an endpoint no entry has, or a
    first-party provider with any base URL set. Its model is built in only when it is that service's compiled
    `defaultModel`; any other model is a string the user typed or picked (a fine-tune id carries an organization
    name), so it is `.custom`.
    `UsageTests` checks both the public lineup and a swapped one, and `make check-catalog-contract` runs them
    against the stand-in lineup;
  - an agent kind is built in only when it is among the registered kinds `AgentTake` passes in from
    `AgentHub.registeredKinds`: the agents this repository builds in and every `AgentHostIntegration` the build
    appends to `AgentIntegrations.hosts`. Any other string a connector reports is `.custom`. The registry lives in
    the app, so this check trusts its caller; kinds are fixed values an integration declares once, and
    `SourceInvariantsTests` pins where `AgentKind(` and `AgentKind.init(` may appear;
  - an engine is built in only when its id is in `SpeechModelCatalog.all`; any other engine is `.custom`.
- **Never in a take's way.** `UsageChannel` hands events to the sink through a buffer that keeps the newest
  `UsageChannel.bufferLimit` events and drops older ones when the sink falls behind; `send` never waits. It counts
  what it drops, and the draining task delivers one `.dropped(count)` event ahead of the next event it delivers,
  so a sink knows how many it missed. A drop counted while that event was already being handed over waits for the
  one after it. Only the senders hold the channel, each privately, handed to them through `attach(usage:)`,
  so no other file can reach `send`. `SourceInvariantsTests` pins where the sink, channel, and event types may be
  named and where each event case may be written; none is built on the capture path. These pins catch accidental
  drift, not every spelling; that an event carries no text rests on the event types and `UsageTests`.
  `AudioCapture.start` reads the target device's transport off the main thread before arming.
  `publishBoundInputName` reads the bound device's transport on the control queue into that start's record. A take
  reports the transport of the device that delivered its first buffer, not one a later restart moved to; a failure
  before binding reports the target's transport, if known.
- **Schema version.** `UsageEvent.schemaVersion` changes whenever an event's shape or meaning changes: a case,
  field, or enum value added, removed, or renamed, or a value that now means something else (as when `ConfigRef`
  stopped carrying user-made ids, version 2). A sink reads it once at launch to know what it is decoding.
  `UsageTests` pins a fingerprint of a sample that walks every value of each enum an event carries to the version,
  so a shape change without a bump fails. Exhaustive switches beside it map each case of an event, an outcome, an
  insertion decision, and a reference's origin onto a list of known cases, and the test fails until the sample
  holds every one, so a new case cannot slip past the fingerprint. A change of meaning has no such check,
  so its author bumps by hand.
- **Order.** A follow-up can reach the sink before what it follows: an agent receipt that lands while the take is
  still sending is reported at once, and Sounded Wrong said while its reply still plays arrives before the reply's
  event. A sink joins events on the take id or the reply id.
- **No sink in this repository.** No type in `Sources/` conforms to `UsageSink`; what a downstream sink keeps or
  sends, and what it tells its users, is that build's own.

## Build variants

**Build variants** (`KEYSCRIBE_VARIANT`, default `dev`; `AppVariant` resolves the running bundle to
dev, production, or a `custom` white-label identity): `./make-app.sh` builds the isolated
**KeyScribeDev.app** (`com.keyscribe.app.dev` — its own config dir, TCC grants, and Keychain service;
orange menu-bar tint) so it runs alongside an installed production app; `./release.sh` forces the
production **KeyScribe.app** (`com.keyscribe.app`, Developer ID, hardened runtime, notarized + stapled
DMG). `./release.sh patch|minor|major|beta` bumps the tag, builds, notarizes, and prints the publish steps —
it stops before pushing anything public. Variant plumbing: `AppVariant` (KeyScribeKit) resolved through
`KeyScribePaths`/`KeychainStore`; **downloaded models are shared** (pinned to `KeyScribe/models`, never
per-variant — the easy-to-miss part).

## Shipping a release

**Shipping a release** (`./release.sh patch|minor|major|beta` → `make ship`): the build + double Apple
notarization (app, then DMG) takes ~10–30 min, so it is a **background + poll** job, not a foreground
one (see the global "Command Execution" discipline). Write the log to a file and `tail` it. Two resume
footguns: (1) if a `patch`/`minor`/`major` run already created the next tag, re-running with the bump
arg creates a *duplicate later* tag and errors on `tag already exists` — instead resume with a **bare
`./release.sh`** (or `make ship` with no bump) which builds from the existing tag. (2) an orphaned
`swift-package`/`swift-test` can hold a stale `.build/.lock` (it caches the PID, rechecks, but a wedged
process never clears it) and silently block all builds — if a build reports `Another instance of
SwiftPM (PID: …) is already running` for minutes, confirm that PID is dead (`ps -p <pid>`), then
`rm -f .build/.lock` and relaunch. Do not stack concurrent `make ship`/`make release` invocations:
they race on the lock and on `make publish`.

## Betas and release branches

**A beta is a tag on `main`, never a branch.** `make ship BUMP=vX.Y.Z-beta.1` starts one, `make ship beta`
cuts the next, and `make ship minor` (or `patch`/`major`) promotes it: relative bumps count from the latest
release tag behind HEAD, and every new tag must be newer than all version tags behind HEAD
(`scripts/release_tools.py`, tested by `make test-release-tools`). A beta takes the same full `make preflight`
gate as a release. Publishing marks it a GitHub prerelease, posts its appcast item to the `beta` channel
(`UpdateChannels`), and leaves the Homebrew cask alone. The app finds beta items only when `[updates] beta` is
on; every install also gets every release.

**Ordering is by version; upstream's build numbers have to agree with it.** The contract any build relies on (tag
forms, version order, release-branch traceability, the updater contract) is
`docs/reference/releases_and_updates.md`. Upstream's own updater is Sparkle, which offers whatever has the higher
`CFBundleVersion` (the commit count), so two guards keep build order equal to version order: `release.sh` refuses
a new tag on a commit that already carries a version tag (the two would share a build number), and the appcast
write refuses an item whose build order disagrees with any item already in the feed.

**Fix a release while a beta is out on a release branch**, never on `main`: branch `release/X.Y` from the
release tag, `git cherry-pick -x` the fix from `main` (a change with no `main` commit says `No main commit: <why>`
instead; `release.sh` refuses to tag a release branch otherwise), and `make ship patch` there. Its smaller commit count keeps it
away from beta users, who already have the fix; a branch that outgrew `main`'s count is refused at the appcast
write. `scripts/publish.sh` writes the feed on `main`, since installs read it only from there: it refuses first
if local `main` holds unpushed commits (they would ship with the feed), then switches back, also on failure.
Releases don't go through the lander, which refuses any branch that changes `appcast.xml`: pushing a change of that file
to `main` publishes an update to every user (`working-in-branches.md`).
A release's notes start at the release before it, so they cover its betas' changes.

## The release gate

Agent development uses `make verify-agents-unit` for all unit and connector checks and `make verify-agents`
for the complete live gate (`Tests/AgentConformance/README.md`). The runner owns deadlines, logs, failure
bundles and exact-input receipts; it builds with `KEYSCRIBE_APP_OUTPUT` under `.verification/artifacts/`
so the normal dev app bundle is left alone. `CHECKS=<ids>` selects a partial run and `FORCE=1` requests a
fresh run. A partial run is never recorded as a passing full gate. This does not replace release preflight.

**The release gate is mandatory and enforced: `make preflight` (→ `scripts/preflight.sh`) must pass
before anything goes public.** `swift test` green is NOT sufficient — it runs on the dev build, but
releases break on what only exists in the notarized artifact (TCC grants rebinding to the new
signature, hardened-runtime entitlements, the signed MLX shader bundle, Gatekeeper quarantine,
first-run onboarding, the permission-gated trigger matrix). Preflight runs the automated build/packaging
+ functional gates and walks the human smoke checks on the freshly-installed production app, then writes
a commit-keyed stamp (`.preflight-pass`). `scripts/publish.sh` **refuses to publish without a matching
stamp** (override: `KEYSCRIBE_SKIP_PREFLIGHT=1`, i.e. shipping unverified). `make ship` chains
release → preflight → publish. Full contract + rationale: `docs/development/release_testing.md`.

## Entitlements and Info.plist

`KeyScribe.entitlements` (hardened-runtime) is carried by the public `KeyScribe` target in
`App/project.yml`; the dev target omits it (a teamless self-signed cert can't authorize it). Keep its XML
comments free of `--` — AMFI's strict parser rejects them. The bundle's `Info.plist` is a tracked
source at `Resources/Info.plist`; Xcode substitutes `CFBundleShortVersionString` (git tag),
`CFBundleVersion` (commit count), and the variant's bundle id/name — don't hand-edit those keys.
