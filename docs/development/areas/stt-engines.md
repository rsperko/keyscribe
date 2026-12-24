# Speech-to-text engines

Read before adding or changing a speech model, an engine adapter, the no-speech gate, the empty-transcript recovery, or recognition bias.

## Compute units

**No Core ML prediction in the app may reach the GPU.** This includes `.cpuAndGPU`, `.all`, and
library defaults that include the GPU. Core ML's GPU path runs through MPSGraph, which has raised
exceptions and asserted inside predictions on macOS 27 (FluidAudio #843 and #1103, FB24243070).
The exception catch can turn an exception into an error, but an MPSGraph assertion still ends the app.
Cohere Transcribe 2 measured 3.9× faster on the GPU of an M5 Pro, then aborted a downstream app on an
M3 Pro under macOS 27.2.1 during its post-download self-test (2026-12-15); it now runs on the Neural Engine.

Document the measured reason for a compute route here, naming the Mac and macOS version. Re-measure
on a new major macOS version. Bump the compile-cache route when changing compute units.

Every Core ML load in the app names its compute units, because a library default can include the GPU
(WhisperKit's mel, the spoken voice's tail before macOS 27, Cohere's alignment heads). Three source rules hold
this, each with lines it must flag and lines it must pass in `SourceInvariantsTests`: the GPU unit names
(`.cpuAndGPU`, `.aneTailGpu`, `KokoroAneComputeUnits.default`) appear nowhere in the app but the dev voice-route
sweep; `.all` appears in no statement that names compute units, however it is wrapped, and nowhere in the body
of a declaration typed `MLComputeUnits`; and every call of a Core ML construction API the app uses, WhisperKit's
included, passes its compute argument across the whole call (a `WhisperKit` call may pass a configuration
instead, which is checked in turn; `SourceInvariants.explicitComputeCalls` lists the calls). The rules read the
source text as written: a call spelled `Type.init(` or `.init(`, a declaration typed `MLComputeUnits?`, and a value
built elsewhere and passed in are caught only by the tests below.
`NoGPUComputeUnitsTests` reads the units each engine passes, so a value that reaches the GPU fails a test.

Measured 2026-12-17 on an M5 Pro (macOS 27.0.1) and an M1 Pro with 16 GB (macOS 26.5.2), in that
order below. Dictation measurements used the 107-clip `corpus/stt` set.

- **Whisper Large v3:** the standard build uses the CPU for mel and the Neural Engine for the encoder
  and decoder. One-time preparation took 65 s / 215 s; subsequent loads took 0.84 s / 1.3 s. Per dictation:
  0.62 s / 1.1 s, RTF 0.153 / 0.278, WER 6.9% on both. The catalog's RTF, 0.143, was measured later that day on
  the M5 Pro by the rule in `docs/reference/stt_benchmarks.md`, on the corpus with its dictionary terms removed. Peak process footprint was about 85 MB; resident
  memory was about 240 MB. The former GPU Turbo build on M1 took 2.4 s per dictation, RTF 0.574, and
  3.6 GB resident. Turbo took 557 s to prepare on the M1 Neural Engine; on M6, preparation was reported
  at 20+ minutes with disk-filling swap (argmax-oss-swift #560). That preparation cost is why the
  standard build ships. It installs into its own folder; the Turbo folder stays until the standard build
loads (see Preparation and stand-in takes).
- **Whisper Small:** the same compute route took 19 s / 41 s to prepare, 0.24–0.41 s per dictation,
  and scored 7.9% WER (GPU 7.7%). On M1, memory was 79 MB vs 1.18 GB on GPU.
- **Parakeet TDT-CTC 110M:** CPU WER was 11.8% / 11.5% (GPU 12.0%); first dictation took 54 / 75 ms
  (GPU 412 / 226 ms), later dictations 30 / 50 ms (GPU 15 / 33 ms). Memory was 18–32 MB vs 189–336 MB
  on GPU. The Neural Engine still decodes blank on macOS 27.0.1; an M1 Pro on 27.3 decodes (below).
- **Spoken reply voice:** the vocoder uses the Neural Engine; noise and tail use the CPU. The CPU-tail
  route took 61 / 50 ms of compute per second of speech versus 129 / 52 ms on the GPU-tail route,
  with no failed takes.

Re-measured 2026-12-22 on the M1 Pro with 16 GB under macOS 27.3 (26C62), one run, against its macOS 26.5.2
results above. Every speech model and the spoken reply voice passed. No compute route changed.

- **Accuracy:** WER matched, except Parakeet TDT-CTC 110M on the CPU (11.5% to 11.8%) and Whisper Large v3 with
  bias (5.9% to 5.8%). Cohere Transcribe 2 Nano scored every clip, but neither run recorded its WER.
- **Speed over the corpus:** slower for Parakeet TDT v3 (RTF 0.016 to 0.048), Whisper Large v3 (0.278 to 0.354)
  and Whisper Small (0.122 to 0.165). The other recorded RTFs, Parakeet Ultra and Unified included, moved by
  0.013 or less. With a single run each, the cause is unknown. On the warm-up clip, Parakeet TDT v3's first
  pass went from about 80 to 100 ms; its later passes stayed at about 62 ms. Later passes were about 3% slower for
  Whisper Small and 10–13% for Whisper Large.
- **Parakeet TDT-CTC 110M on the Neural Engine:** it decodes on this Mac under 27.3, at 11.5% WER and RTF 0.006
  against 0.012 on the CPU. No earlier Neural Engine run on this Mac is recorded, and the M5 Pro was not re-run, so
  this does not show that 27.3 fixed the blank decodes. The Neural Engine compiler still logs the `multiple of 8`
  error that came with them on 27.0.1 (see *Platform facts*), so the model stays on the CPU.

The Neural Engine compile was cached across processes on every tested macOS build. The June 2026
observation that Whisper paid for the compile on every load no longer holds.

## Core ML compile cache

Core ML keys its cached compiles by model path and file identity, so reinstalling at the same path can leave
an orphan. The app records cache paths created during a model load or spoken-voice synthesis in a local
ledger, tied to the installed model files and the catalog's compute route. Windows without a compiled Core ML
model record nothing. If any tracked owner of a path is no longer current, the app reclaims the path after
all tracked windows finish, including windows in another process. A dev CLI run beside the app may cost the
app one recompile. At launch the app also removes older OS-build caches when the current build has a cache
and sweeps untracked entries once per build. If a window blocks the sweep, the next launch tries again.
The dev CLI records loads and reconciles removals but does not sweep.

A path that a live entry claims is never reclaimed, even when a dead entry claims it too: two overlapping load
windows each record the other's new paths, and reclaiming them would cost the live model its compile. Keys
outside the speech catalog (the spoken voice, the voice-activity model) take their current route from
`CompileRoutes`, fed by the owner's own constant.

## Preparation and stand-in takes

A catalog entry with `slowFirstLoadPerOSBuild` compiles on its first load under each macOS build, which takes
minutes on the Neural Engine where later loads take about a second. It is ready when it is loaded, or when the
compile-cache ledger for this build has a live entry for its key, install folders and current route with every
path present (`ModelReadiness`, `CoreMLCompileCache.isCompiled`). A load window that throws records its paths for
cleanup but marks them failed, so they never count until a later load of the same install succeeds. The cache
keeps the answer in memory and refreshes it when a load window closes and after each reconcile, so a press reads
no file.

`EngineKeeper.preload` prepares a flagged model that is not ready instead of preloading it, whatever the
eviction tier: one preparation at a time, started only while no take runs, then the tier's eviction. An install
that is incomplete is loaded through `load(progress:)`, which downloads it. A preparation that reports no
progress for `EngineKeeper.preparationStallSeconds` (480 s, over twice the slowest measured preparation, 215 s
for Whisper Large on an M1 Pro, 2026-12-17) counts as failed; a load that finishes later still makes the model
ready. A failed preparation is not retried until the next launch. The model's self-test runs only when the load
itself fails on a complete install: a failed download or reinstall is not a health failure, and a stall runs no
test while its load still runs; if that load fails later, its failure decides as any other.

The stand-in is Apple Speech, and nothing else: after a macOS update every other Core ML model needs its own
compile too. A take uses it when the selected model is flagged and not ready at press, Apple Speech is usable,
and its assets for the Mac's language are already installed (`SpeechEngine.loadsWithoutDownload`, checked when
the model is selected or the app launches, never on the take path), whatever the selected model's languages.
Its recording limit and recognition-bias choice apply, and it follows the eviction tier like any engine. If its
load fails, the take hands back to the selected model and makes the bias choice again. A take on a selected model
that is being prepared waits for the preparation to end instead of the general load deadline; when the
preparation fails it uses Apple Speech if it can and otherwise ends at once, never starting a second load of the
same model (`ModelPreparation.commitLoad`, `ModelPreparation.afterPreparation`). Later takes that session, while
the model is neither loaded nor compiled, take the same route without waiting, and a press does not warm it. A
system-managed engine has nothing to evict, so a take on it leaves the idle-eviction slot to the model that
needs it. A scripted take never uses the stand-in: it waits for its model, or ends with "isn't ready yet". The
orderings are the grid in `ModelPreparationTests`; the scripted takes' grid is in `ModelPreparationWiringTests`.

While a slow-first-load model is selected, if Apple Speech is usable but its language files are not ready, the
app asks macOS to install them in the background. The request is decided only between takes, at most once per
launch, for the model selected at that moment; the download may finish during a take, and a failed request is
retried on the next launch. `AppleEngine` runs one install at a time, so the request and a load of Apple Speech
share it. macOS fetches the files from Apple without sending
any user audio or text.

Measured on macOS 27.0.1, 2026-12-17: for `en_US`, `AssetInventory.status(forModules:)` reported `.supported`
even though `SpeechTranscriber.installedLocales` listed the locale. The install request returned `nil` (no
download), reserved the locale for the app, and changed its status to `.installed`. The reservation survived
relaunches under the same app identity. Use `--apple-assets [<locale>]` to check availability without installing;
add `--install` to request installation and see the status in the current and a fresh engine.

An entry's `supersededInstallDirs` names the folders an older build of it used. While one of them is on disk, the
selected model whose own install is incomplete stays installed (`ModelMaintenance.awaitingReinstall`), so
preparation downloads it on every launch until it loads; a load of the complete install then removes the older
folder (`CompileTrackedEngine`). Any other model whose own install is incomplete shows as not installed, and the
launch reconcile removes the older folder of a model that was installed or is complete
(`ModelMaintenance.supersededDirsToRemove`). Deleting a model removes its older folders too, and its size
counts them while they exist. The models folder is shared between builds: an older build that still expects the
older folder finds it gone and drops the model from the installed list, and the next launch of this build adopts
the complete install again.

## Platform facts

- **STT (Parakeet/FluidAudio):** reload-from-cache ~0.13s, transcribe 74–90ms, resident
  ~27–38MB on short speech. Eviction is nearly free. API:
  ```swift
  import FluidAudio
  let models = try await AsrModels.downloadAndLoad(version: .v3)
  let manager = AsrManager(config: .default)
  try await manager.loadModels(models)
  var decoderState = try TdtDecoderState()
  let result = try await manager.transcribe(url, decoderState: &decoderState)  // result.text
  ```
- **macOS 27 may require an entitlement for BACKGROUND Neural Engine use — UNMEASURED, do not "fix"
  it blind.** Apple ships `com.apple.developer.background-tasks.continued-processing.inference`
  ("Background Inference"), listed **iOS/macOS 27.0+ (Beta)**. Its Discussion says the system requires
  it for **any** Neural Engine access while the app is in the background, *regardless of* a continued
  background task — and that second sentence is the only part that can apply to macOS, since
  `BGContinuedProcessingTask` does not exist there (the sibling `…continued-processing.gpu`
  entitlement is iOS-only, which is why this is easy to dismiss as inapplicable).
  **Why KeyScribe is exposed:** it is `LSUIElement` and by construction dictates into *another* app,
  so it is essentially never frontmost. Parakeet normally uses the Neural Engine through FluidAudio,
  as does the Silero VAD; Whisper also uses the Neural Engine, while Qwen3 runs on MLX, not Core ML.
  **What is NOT known** (searched 2026-09-09, no evidence either way — do not invent an answer):
  whether an actively hotkey-driven menu-bar agent counts as "background" at all; whether the
  capability is approval-gated; whether a Developer ID (non-App-Store) app can carry it. Adding the
  key speculatively is NOT free: a `com.apple.developer.*` entitlement can require an embedded
  provisioning profile, which `release.sh` does not produce — that risks AMFI killing the app at
  launch, which is the same class of failure `make-app.sh` already documents for dev signing.
  **How to actually measure it** (cannot be done on macOS 26, and CANNOT be done with the dev build —
  the teamless self-signed "KeyScribe Local" cert cannot authorize such an entitlement):
  1. macOS 27 beta on a spare volume; build via `release.sh` (Developer ID).
  2. Dictate while KeyScribe is NOT frontmost (its normal state) and sample
     `sudo powermetrics --samplers ane_power`.
  3. `.build/checkouts/FluidAudio/Scripts/ane_profile.swift` reports the compute-unit **plan** only —
     it will still say ANE even if the runtime is denied, so the power trace is the ground truth.
  4. Silent-fallback signature: ANE power at zero **plus** a latency regression at unchanged WER.
  **One macOS 27 Neural Engine failure IS measured, and it is a different mechanism from the entitlement
  question above — do not fold them together.** On macOS 27.0.1 (2026-10-07) Parakeet TDT-CTC 110M on
  FluidAudio's default `.cpuAndNeuralEngine` loads without error and decodes every clip to blank (100% WER,
  1/35 `--commands-check` against a 28 baseline) while the ANE compiler logs `kernel width and height
  should be multiple of 8 for large kernel but are 512 and 1` — 512 is that model's encoder width, and it is
  the only Parakeet whose preprocessor+encoder is one fused model on the ANE. Every other engine on the ANE
  was unaffected, and the v0.8.0 binary that passed preflight on macOS 26.6.2 fails identically on 27.0.1.
  Running that model on the CPU restores transcription. A silent blank decode is precisely the failure
  shape the release gate exists for — it shipped in 0.8.0 only because preflight had never run on macOS 27.
  **Two gaps this exposes regardless of macOS 27:** `preflight.sh`'s `a-entitlements` greps only for
  the literal `com.apple.security`, so it cannot see a missing or malformed `com.apple.developer.*`
  key; and **no preflight gate measures latency/RTF** — `b-benchmark` gates WER only, and an ANE→CPU
  fallback moves latency, not accuracy, so it would ship unnoticed.
- **FluidAudio logs below error level are dropped app-wide** (`DependencyLogging.configure()` at launch),
  for Parakeet, Silero VAD and the model downloader as much as the spoken result voice, because some of
  them carry transcript text. Diagnosing a FluidAudio engine from its own warnings means lowering
  `AppLogger.minimumLevel` in a local build; KeyScribe's own `Log` categories are unaffected.

## STT engines

Before adding a model, check `docs/reference/stt_benchmarks.md` *Models evaluated and not shipped*: a model
measured and set aside there needs the reason it names to reopen it.

Every shipped model is one entry in `SpeechModelCatalog.all`, with in-app download/install; its family
is an `EngineKind` and its bias capability is `supportsRecognitionBias`. **Read the catalog for the
current list — never restate it here.** Where a model biases at all, the mechanism is engine-family
policy: Qwen3 uses native context, Whisper uses decode-time prompt tokens. `supportsRecognitionBias`
is the source of truth for which models bias; do not restate that roster here either. The dictionary still prefers a user's spellings on **every**
engine via after-transcription recovery (`FuzzyStage`), which now runs whenever the mode's merged
dictionary is non-empty — no per-engine toggle. Engines are
wired through a single **`EngineRegistry`** descriptor list (catalog ↔ constructor) that the
provider, download path, install reconcile/delete, and the benchmark all derive from — adding an
engine is one descriptor + one catalog entry. **Parakeet Unified is the one exception to "one
descriptor + one construct case" being the whole story**: `AsrModelVersion` has no Unified case, so it
is reached through a separate `UnifiedAsrManager` and therefore a separate adapter
(`ParakeetUnifiedEngine`) under the same `.parakeet` kind. Two traps live there — its `loadModels(to:)`
takes the **base** models dir (the SDK appends the bundle name itself, the opposite of
`AsrModels.downloadAndLoad(to:)`), and it is the **only Parakeet that emits punctuation and
capitalization**, which is net-neutral on `--commands-check` (measured: it fixes `np_period`, which TDT
v3 fails for lack of a period, and breaks `sc_cb`; both engines land 30/35). `load(progress:)` is on the `SpeechEngine` protocol;
each engine owns its install footprint (`installDirNames` / `installState`); audio decode is shared
(`AudioDecoder`).

**The Apple entry is one catalog entry running one of two Apple models**, resolved once per engine load by
the pure `AppleSpeechModelChoice`: **Apple Speech** (`SpeechTranscriber`, Apple's current on-device model)
wherever `SpeechTranscriber.isAvailable` and the locale is supported, else **Apple Dictation**
(`DictationTranscriber`, Apple's earlier dictation model — broader Mac/language coverage, and it applies
keyboard-dictation commands to the transcript itself, with no API option to stop it). The fallback is
automatic, and Settings says which one is in play and why. **Map the locale through each model's own
`supportedLocale(equivalentTo:)`, then require the result to be in that model's `supportedLocales`**
(`AppleSpeechModelChoice.coveredLocale`). The mapping does the regional remapping (`en_150` → `en_US`,
`zh_Hant_TW` → `zh_TW`) but is not a support check: on macOS 26.6 it returns `nl_NL` for `SpeechTranscriber`
though that model does not list Dutch. Trusting the mapping alone sent Dutch, Polish, Russian and Swedish
Macs to a model that cannot run them instead of to Apple Dictation: the asset install then fails
(`transcription.nl asset unavailable after attempted download`), and skipping the install makes
transcription fail with a misleading "Audio format is not supported" (as measured, 2026-09-26). A language neither covers (`is_IS`)
resolves to no model at all, which must refuse to load rather than claim Apple Dictation. **A failed Apple
Speech download also falls back** (`AppleSpeechModelChoice.afterSpeechFailedToLoad`): an upgraded user
whose Apple Dictation worked yesterday must not lose dictation because they are offline on the first load.
`AppleEngine` retries the Apple Speech download in the background (at the fallback and at each later
dictation's prewarm, one attempt in flight) and switches on success; Settings and the benchmark's
`· apple:` line read the live fallback, so the benchmark loads the engine before announcing. Do not split it into two entries: nobody
should choose the older model where the newer one runs. `DictationTranscriber` was originally chosen
only because it honored `contextualStrings`; that reason left with Apple recognition bias. **Every Apple
measurement must name the model that produced it** — `--apple-model dictation` (or
`KEYSCRIBE_APPLE_MODEL`) forces the fallback on a Mac that would never reach it, and each benchmark /
commands-check run prints `· apple: Using …` to stderr.

A dev **STT benchmark** (`KeyScribe --benchmark <dir> [--engines …]`, runner + pure scoring in
KeyScribeKit) measures WER (biased vs unbiased) / term recall / RTF over recorded clips. On a
107-clip single-voice corpus, the then-leading engines (Whisper Large v3 Turbo, Qwen3-ASR 1.7B, Whisper
Small) clustered around 5.7–6.0% biased WER; Apple Speech measured 8.7% and its Apple Dictation
fallback 12.6% (as measured 2026-09-25). These numbers are
speaker/mic/room dependent — reference table + caveats in
`docs/reference/stt_benchmarks.md`, reproduction in `corpus/stt/README.md`. The shipped list order is
**recommended-first, grouped by engine family** (catalog order in `SpeechModelCatalog.all`), not
benchmark rank — a single-voice ranking can't carry that authority and would fight the
"Recommended" badge on the default.

**Every model carries measured accuracy and speed plus a lifecycle stage, all catalog data.** Each entry
stores its no-dictionary average WER and real-time factor; `accuracy` (`SpeechAccuracy`) and `speed`
(`SpeechSpeed`) are computed from them relative to the best offered model, under the rule in
`docs/reference/stt_benchmarks.md` ("Accuracy and speed labels") — re-measure when a model is added or an
engine dependency moves, never edit a label by feel. `isLegacy` is the deprecation path: a legacy model keeps working but is
not offered at first run, trails the catalog, and shows a "being phased out" advisory naming the
recommended model; no sooner than one release later it is **retired** — removed from `all` and added to
`retiredDisplayNames`, which moves its users to a usable model with a notice. Never retire a model that was
not legacy in a shipped release, and never switch a user off a legacy model automatically.

**Measure the warm-up clip for every new model.** After a load, `EngineKeeper.warm` transcribes the bundled
warm-up clip once, for engines whose `benefitsFromWarmupClip` is true, so the first real dictation does not pay
a slow first inference. A clip already running when the user releases holds the engine lock, so it is a cost
for a model whose first inference is no slower than its second. Run `KeyScribe --warmup-probe --engines <id>`
(load time, then the clip three times) and keep the clip only when the first run is at least 100 ms slower than
the second. `WarmupClipChoiceTests` lists the measured choice for every catalog id and fails for a model with
none. Measured 2026-11-11 (first / second run): Whisper Large v3 Turbo 3,627 / 476 ms, Whisper Small 444 / 194 ms,
Parakeet TDT-CTC 110M 187 / 16 ms keep it; the other Parakeet models (≤ 56 / 35 ms) and Qwen3-ASR (110 / 47 ms
and 216 / 129 ms) do not.
Measured 2026-12-14: Cohere Transcribe 2 Nano 117 / 92 ms does not keep it. Re-measured 2026-12-15 on the Neural
Engine: Cohere Transcribe 2 966 / 690 ms keeps it.

**Pin a Hugging Face revision when the model repo is re-exported in place.** The Cohere Transcribe Core ML
repos have been re-exported under the same name, so `CohereModelProfile` carries the commit each model
downloads and `DevCLI.handleFlags` registers it in FluidAudio's `ModelRegistry.revisionOverrides` before
anything downloads. Moving a pin is a model change: `verifyInstalled` stops accepting the old download, so
every user downloads the model again. Re-measure it like a new model.

## Checking a change live

Check a speech-model or pipeline change in two steps, and run the second only after the first passes.

1. **Without the app.** `--benchmark <dir> --engines <id>` for accuracy, `--commands-check <dir> --engines <id>`
   for the spoken commands and the pipeline without the rewrite, `--warmup-probe --engines <id>` for the first
   inference, and the silence sweep below. They load the engine in their own process and touch no window.
2. **In the running dev app, a dry-run take.** Run the binary of the dev build that is running, with a corpus clip:

   ```bash
   KeyScribeDev.app/Contents/MacOS/KeyScribe --agent-take-wav corpus/stt/<clip>.wav \
     --mode "<mode name>" --engine <engine id> --dry-run [--json]
   ```

   The take is a real press, recording and release with the clip in place of the microphone. The app's own
   engine keeper loads and warms the engine, both mode resolutions run, then the text stages and the mode's
   rewrite, and the take stops before its output. `--engine` takes a catalog id (`SpeechModelCatalog`) of an
   installed model and uses it for that take only: the selected engine stays selected, and an engine that is not
   the selected one is freed after the take. Without it the take uses the selected engine. The take never goes to
   Apple Speech in place of a model that is not ready yet. Without `--mode` it takes the first Agent mode.

   It prints `agent-take: dry run — <mode> — <engine> — <destination>: <text>`; `--json` carries `mode`,
   `engine`, `destination`, `text`, `outcome` and `problem`. The destination is where the text would have gone:
   `insert`, `speak`, `agent`, `command` or `selection`. The outcome is `dryRun` when the take produced its text,
   and otherwise the take's own outcome: `noSpeech`, `failed`, or `localFallback` when the rewrite fell back to
   the local text. The command exits non-zero when the take ends without text.

A dry run inserts, sends, runs and speaks nothing, draws no HUD, plays no cue, leaves other audio alone and writes
no History, so it is safe on a Mac someone is using. It is refused while the app shows or runs something (a
take, a card, a choice, a clicked command), and the user's own trigger cannot end it. Without `--dry-run` the
same command pastes into the front app or sends to the agent in front: run that only on a machine nobody is
using.

What a dry run does not cover:

- The real microphone and capture path: check those with `make capture-probe`.
- The HUD, its focus, insertion and agent delivery.
- An Agent take's recipient: the whole transcript is rewritten, without parsing an address out of it first.
- Voice-command modes and modes that read the selection: they stop before running and report the transcript.
- The help and cancel phrases: a dry run reports them as text.

The press still reads the focused field of the front app, to know whether it is a password field, and a mode
with a rewrite connection still calls it.

## Silence / no-speech behavior — exercise every new model

**First line of defense: the audio-side no-speech gate.** A finished take runs once through Silero VAD
(`SpeechPresenceDetector` adapter over FluidAudio's `VadManager`; verdict logic in the pure
`SpeechPresenceGate`, KeyScribeKit) BEFORE transcription — `DictationController.presenceReading`, at the
commit call site after `finishDraining()` and before transcription. Admission is a minimum
speech **duration**, not a take-level max: fewer than `minSpeechChunks` (2) of the 256 ms chunks clearing
probability `0.30` is `.noSpeech` (a digital-silence peak short-circuits without even invoking the model),
and the dictation is suppressed with the same `.noSpeech` UX as an empty transcript — nothing is
transcribed or pasted. **The two-chunk minimum is load-bearing and confidence cannot replace it**: a stray
trigger press puts exactly ONE hot chunk in front of the model (a breath, a lip smack, the key itself) and
those score as high as **0.92** — higher than the weakest chunk of many real takes — so any single-chunk
admission rule, at any confidence, readmits the whole bug. See `corpus/blips` for the measured
populations and the shortest real take that pins the minimum at 2. An empty probability vector is
`.noSpeech`, NOT fail-open: the detector returns early with `modelUsed: false` whenever the model could
not run, so reaching `evaluate` means it ran and the take was too short to fill one chunk. Note
`speechStart` is deliberately NOT coupled to `minSpeechChunks` — it stays "first chunk clearing the
threshold" because it is the trim boundary for the leading-silence recovery below. This closes the whole
engine-silence-artifact class in one move
(Qwen3's biased-dictionary echo on silence, Whisper's `Thank you.`, Apple Dictation's `No`), which a string
denylist provably cannot (see below). The gate **fails open**: a missing VAD model, an error, or a
timeout proceeds to transcription unchanged, so the transcript-level checks below remain the mandatory
second line. The ~1 MB model downloads alongside speech models into the shared `models/silero-vad/`.

Because the gate is fail-open, **every STT model added to the catalog must STILL be exercised against
silent/near-silent audio before it ships** — the artifact table below is the second line of defense, not
optional. Engines disagree wildly on what they emit for "nothing was said" and KeyScribe's `.noSpeech`
guard (`DictationMachine.outcomeForTranscript`) keys off the **heard (raw) transcript**, not the final
text: silence short-circuits only because its heard transcript is whitespace-empty, so any non-empty
artifact an engine emits gets pasted, atomically-undoable, and (worse) is indistinguishable from a real
short dictation. (The guard deliberately does **not** whitespace-test the final text — that
would drop a command-only utterance whose output is a bare control char like `"\n"`; it checks the final
text only for emptiness.) Reproduce with the `--raw` benchmark over generated silence:

```bash
# 16k mono clips: pure silence at several durations + quiet hiss + a faint blip
for d in 1 2 3 5; do ffmpeg -f lavfi -i anullsrc=r=16000:cl=mono -t $d -c:a pcm_s16le sil_${d}s.wav; done
ffmpeg -f lavfi -i "anoisesrc=r=16000:a=0.02:d=3:seed=33" -c:a pcm_s16le hiss.wav
# manifest.json: { "schemaVersion": 1, "clips": [{ "id": "<wav-basename>", "file": "<wav>", "text": "" }, …] }
./KeyScribeDev.app/Contents/MacOS/KeyScribe --benchmark <dir> --engines <new-id> --raw
# And exercise the gate itself over the same clips (verdict + max probability + latency per clip):
./KeyScribeDev.app/Contents/MacOS/KeyScribe --vad-probe <dir>   # silences/hiss → suppressed; real speech → 100% speech
# --chunks adds the per-clip probability vector + how many chunks clear the threshold (the admission axis).
# A clip may state `checks.vad.presence` ("speech"/"noSpeech"); the probe then PASS/FAILs and exits 1 on a
# miss. It fails CLOSED: an expectation whose wav is missing is a failure (corpus wavs are gitignored, so a
# fresh checkout must not report a vacuous pass), and any presence value other than those two fails decoding
# rather than silently dropping the assertion.
./KeyScribeDev.app/Contents/MacOS/KeyScribe --vad-probe corpus/blips           # the admission-rule gate
./KeyScribeDev.app/Contents/MacOS/KeyScribe --vad-probe corpus/commands        # the false-negative floor
```

`--raw` prints `RAW\t<engine>\t<clip>\t<hypothesis>`. A pair that could not be decoded gets
`<error: …>` in place of the hypothesis, and the run exits non-zero.

**Two gates, and a change to `minSpeechChunks` must clear both.** `corpus/blips` is the
suppression side (empty presses that must not be admitted) and carries the whole margin — its
`short_right_now` is the only clip anywhere sitting exactly on the minimum. `corpus/commands` is the
false-negative side: every clip asserts `presence: "speech"`, and they are the shortest real
utterances in the corpus. It is a **coarse** floor, not a fine one — most are `say` TTS
(clean and unclipped, an easier case for VAD than a real fast-release take), and measured today every
clip clears 4+ chunks against a minimum of 2. It catches a gross regression; only `blips` measures the
margin. The population that would actually expose a too-high minimum — a real one-word take clipped by
a fast trigger release — is **declared but not yet recorded**: `corpus/blips`' `clip_*` entries are
fast-release twins of the `short_*` clips, carrying no `checks.vad` until measured (procedure and
decision rule in `corpus/blips/README.md`, "Fast-release twins"). Record those before raising the
minimum — and note that until they exist, no evidence in this repo bounds the false-negative side for a
clipped take.

Empirically observed no-speech output (2026-07-01, one machine — deterministic per fixed input, but
**content-dependent** across different silences, so treat as representative, not exhaustive):

| Engine | Output on silence/near-silence |
|---|---|
| Parakeet TDT v3 / TDT-CTC 110M | `""` (clean empty — greedy TDT discards blanks) |
| Parakeet Unified 0.6B (en) | `""` (clean empty; swept 2026-09-09 over 1/2/3/5 s silence + 3 s and 6 s hiss) |
| Parakeet Ultra | `""` (clean empty; swept 2026-10-13 over 1/2/3/5/7 s silence + 4 s hiss at 0.01–0.05 and 6 s hiss) |
| Qwen3-ASR 0.6B | `""` |
| Whisper Small (en) | bracketed marker `[BLANK_AUDIO]`, **and** parenthetical sound-tags e.g. `(water running)` |
| Former Whisper Large v3 Turbo build (historical) | lexical hallucinations: `Thank you.`, `.`, `...` |
| Qwen3-ASR 1.7B | lexical, e.g. `嗯。` / `哦。` (CJK), and on a biased mode an echoed dictionary term |
| Apple Speech (`SpeechTranscriber`) | `""` on silence (swept 2026-09-25 over 1/2/3/5/7 s); **lexical on white noise**: `.`, `I`, `So` at amplitude 0.02–0.03, `""` at 0.01 and 0.05 (swept 2026-09-26, 4 s and 6 s × three seeds — every clip that emitted text was suppressed by the gate here, but a lone `-` on 6 s of 0.02 noise that passed the gate was reported from another generator) |
| Apple Dictation (`DictationTranscriber`, the fallback) | rare lexical, e.g. `No` (reproduced 2026-09-25 on 3 s silence) |
| Cohere Transcribe 2 Nano | `""` on silence and hiss (swept 2026-12-14 over 1/2/3/5/7 s silence + hiss at 0.01–0.05 and 6 s hiss); **lexical on empty trigger presses**: `Okay.` or `Thank you.` on every `corpus/blips` blip, all suppressed by the gate |
| Cohere Transcribe 2 | the same sweep `""`, the same `Okay.` / `Thank you.` on every blip, and `ハハハ!` on `dbl_tight`, all suppressed by the gate. A standalone run that forced English made up a full sentence from 2 s of silence, so its silence output is content- and setting-dependent |

Qwen3's CJK output is its **language head auto-detecting** on ambiguous noise (`Qwen3DecodingOptions.language`
is deliberately left `nil`; KeyScribe has no language setting and the engine ships multilingual). The fix
is the audio-side gate, not a language pin — do not hardcode `"en"` there.

**Load-bearing conclusion: a string denylist cannot solve this.** The only *safe* strings to strip are
non-lexical annotations no user dictates — bracketed/parenthetical tags like `[BLANK_AUDIO]`,
`(water running)`, `[Music]` (note WhisperKit **does** emit `[BLANK_AUDIO]` here despite upstream docs
calling it a whisper.cpp-only construct — verified empirically, do not trust the docs). The dangerous
outputs (`Thank you.`, `No`, `.`) are real words and must **not** be denylisted — filtering them would
silently drop legitimate one-word dictations. The robust guard for those is the **audio-side VAD pre-gate**
above (was there speech in the audio?) upstream of the transcript, not string matching — now shipped
(`SpeechPresenceGate` / `SpeechPresenceDetector`). This annotation collapse remains for the safe
bracketed/parenthetical strings and as the gate's fail-open backstop. Re-run this the moment a model is
added or an STT dep is bumped — the marker set is engine- and version-specific, and the gate being
fail-open means a new engine's artifacts must still be swept. Validated separation (2026-07-27, one
voice), measured in **chunks clearing 0.30** — the axis admission actually keys on:

| Set | Duration | Chunks clearing 0.30 |
|---|---|---|
| `corpus/blips` empty trigger presses (7) | 0.20–0.51 s | **1** every time (maxP 0.42–0.92) |
| `corpus/blips` shortest real utterance | 0.40 s | **2** |
| `corpus/blips` other short utterances (11) | 0.70–2.85 s | 3–9 |
| `corpus/stt` sentences (106 valid) | — | 6+ |
| generated silence / hiss | — | 0 (hiss maxP 0.198; pure silence never reaches the model) |

Nothing real lands below 2 and nothing empty lands above 1, so `minSpeechChunks = 2` separates them with
the whole gap to itself — but the margin on the speech side is exactly one clip, so **re-measure before
raising it**. `corpus/stt`'s `c69` reads `noSpeech` and that is correct, not a regression: its WAV is 1.1 s
of near-silence that scores WER 1.0 on every engine while its manifest claims an 88-character
sentence — a broken recording worth re-recording, unrelated to this gate. Excluding it, the minimum
take-level max probability over `corpus/stt` is 0.555.

**Admission counts TOTAL clearing chunks, not the longest consecutive run — that is deliberate and
measured.** The intuition that a total count would admit two unrelated noises (press click + release
click) does not survive contact with Silero: it is contextual, so two blips separated by a real gap
score ONE clearing chunk between them, not two (`corpus/blips`' derived `dbl_gap06/10/15/tight` — count
1, run 1, suppressed by either rule). The only derived clip reaching two is `dbl_gap03` (0.3 s gap, the
blips merge), and its run is 2 as well, so a run rule admits it identically. Meanwhile a run rule costs
real margin: `corpus/stt/c72` is genuine speech with **count 6 but longest run 2**, one dropout away
from suppression. `longestRunClearingGate` is kept for diagnostics (`--vad-probe --chunks`), not
admission. `dbl_gap03` is a documented residual gap, not a regression — the old rule admitted it too.

**The inverse failure — VAD heard speech but the engine returned nothing — is recovered, once, generically.**
Parakeet TDT v3 collapses to an all-blank decode on a short take with substantial leading silence
(TDT-v3-only; root cause **unconfirmed** — NVIDIA-NeMo/Speech #15757 is *related* evidence of
silence-sensitive feature normalization, but it is *trailing* silence and a reporter's hypothesis, not a
confirmed diagnosis of this *leading*-silence case). It is a real engine behavior, not one machine's
quirk — observed and verified on a separate machine from the one that verified the recovery. **But there
is no distributable repro:** `corpus/silence-lead/lead_repro1.wav` is a local-only, gitignored,
irreplaceable observation — absent from a fresh checkout, unreproducible by any synthetic construction
tried, so never tune trim behavior against generated clips and never treat a passing corpus run as proof
the bug is gone. Finding a
shareable regression case is open future work; the unit tests are the real safety net. Nothing in the
trigger or the repair is engine-specific, so there is **no `SpeechEngine` hook and no per-engine code**: one
capability-gated policy in `Transcriber.transcribe` re-transcribes the trimmed PCM
(`LeadingSilenceTrim`, KeyScribeKit) when the raw response is empty, the VAD model ran and found speech
after chunk zero (`SpeechPresenceGate.speechStart` — the proof of leading silence), and the engine is
sample-capable with the PCM in hand. The retry runs INSIDE the existing single-flight gate and shares its
one deadline (never extended — it is the wedge protection): it is budget-checked against the first
attempt's elapsed time and skipped rather than risk a spurious timeout. **Never retried:** a nonempty
engine annotation (`[BLANK_AUDIO]` is the engine asserting blank audio, not a silent failure), a fail-open
VAD reading, speech starting in chunk zero, a trim that removes nothing (a `speechStart` of exactly one
chunk — the pre-roll reaches the take's start, so the retry input would be byte-identical and can only
burn the deadline for the same answer), a WAV-only engine (Apple — no trimmed-temp-WAV path exists by
design). Never twice. The
256 ms pre-roll is load-bearing — trimming to 0.768 s turns the repro into a different word. Only the
LEAD is trimmed; trailing audio is never touched. **Once the first pass has returned empty, the recovery
owns every later failure:** an engine error or the shared deadline expiring mid-retry both surface as the
named-model terminal, never a generic `Transcription failed`/`timed out` — a failed repair does not change
what happened (the model produced no text on speech). Cancellation alone keeps its own semantics. When no
text survives, the HUD names the model (`Heard speech, but <model> returned no text`) over a `.noSpeech`
record. One `Log.audio` line per dictation records the decision (engine, audio seconds, whether VAD ran,
`speechStart`, attempted/skipped + reason, trimmed seconds, outcome) — never transcript text. **The gate
closure must never log it**: an abandoned closure keeps running and can still return `recovered` for a
dictation the user saw fail, so the decision is RETURNED as a value and logged only once the gate has
ACCEPTED the result (the deadline path logs `retry-deadline` itself). Whoever owns the authoritative
outcome writes the line, so it always matches the terminal. `--vad-probe` prints
each clip's `speechStart` (the trim boundary).

## Recognition bias — the distractor false-fire gate (exercise every bias-capable model)

**Any engine that ships `supportsRecognitionBias = true` must pass the distractor false-fire sweep
before bias ships enabled.** Run `--benchmark corpus/distractors` (a real phrase acoustically adjacent
to a dictionary term, term never spoken) and `--benchmark corpus/distractors --fuzzy`. The gate is
**substitution fires ≈ 0** over the engine's unbiased baseline — the `sub(bias)` column, fires whose
words are absent from the reference (different words the dictionary put in the speaker's mouth).
**Orthographic snaps are reported but tolerated**: a fire whose words ARE in the reference is the
dictionary snapping spacing/casing ("text field" → "TextField"), which is the dictionary system's
intended behavior — after-transcription recovery does the same by design. The bar and the
counter-example: Qwen3 native context = 0 substitution fires (kept); the removed Parakeet CTC-WS
spotter substituted on 53% of ordinary sentences (removed).
**Re-measured 2026-10-19 on FluidAudio 0.17.7, verdict unchanged.** Every configuration failed the
gate on both Parakeet TDT v3 and Parakeet Ultra: the July pairing reproduced; the SDK defaults with the
documented CTC 110M companion were worse; the acoustic rescue off and the documented short-term floors
and taper still substituted into a quarter to a third of ordinary sentences; and a verify-only policy
over the SDK's non-mutating candidate-evidence API, accepting a candidate only when the acoustic
comparison AND the text gate both passed, was clean on distractors but recovered nothing the text
rules do not already recover — its only gains and all of its new substitutions were multi-word
phrases ("Yuga Bite" → Yugabyte vs "fast app" → FastAPI), and the acoustic margins favored the wrong
ones. The failure lives in the CTC comparison and candidate discovery, not in which Parakeet model
transcribes, so do not re-run it per model; re-open only for a mechanism that is not a CTC
comparison against a sound-alike phrase.
The `supportsRecognitionBias` seam, the `biasTerms` plumbing through the pipeline, and this corpus ARE
the re-entry path for a future engine that biases cleanly — nothing else is kept for that purpose; the
removed spotter lives in git history only.
