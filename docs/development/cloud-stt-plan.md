# Cloud transcription — build plan

The plan for opt-in cloud transcription: the user picks a cloud speech model, and every dictation's audio goes to it,
with an on-device model as the backup. Step 1 moved "acquire the raw transcript" out of `DictationController` behind
a seam; this file is the plan for step 2, the feature itself. All four phases are built (2026-12-20); the feature ships
behind the `cloud_transcription` flag, off by default. `docs/development/roadmap.md` says what has landed.

Read with it: `docs/reference/cloud_speech_findings.md` (what was measured) and `docs/development/principles.md`.

Every `path:line` below was checked against the tree that holds this file when it was written (2026-12-19). Check
each one again before you edit it.

## Decisions already taken

These came from the project owner and are not reopened by step 2:

- **One choice for the whole app.** Cloud is chosen in Speech Models and in the menu's Speech Model list. Every
  dictation uses it, voice commands and agent takes included. There is no per-mode setting. **Use On This Mac** switches
  back.
- **Gemini and OpenAI-style services.** Offered: one tested Gemini option plus OpenAI and OpenAI-compatible services.
  Anthropic is not offered for speech.
- **A home Whisper server counts as cloud** and may use plain `http`. Its setup screen says the audio is not encrypted
  between this Mac and that host. Its model name is typed, and it qualifies only when the built-in test gets text from
  the shipped speech clip and nothing from the generated silent clip.
- **Choosing it is the agreement, as with AI services.** There is no separate consent step and no consent store: adding
  a cloud model and picking it is the agreement, exactly as adding an AI service and pointing a mode at it is. A config
  that names a cloud model is used as it is, like a config naming an AI service. Disclosure comes from the setup
  screen's line, the HUD label `Cloud transcription · <host>` and History.
- **Offered models:** `gemini-transcribe-1` and `gpt-transcribe` (G6).
- **Downstream builds:** off and hidden until someone confirms the build's proxy accepts audio (the seam stays nil, or
  the flag stays off).
- **Add Cloud Model mirrors Add AI Service** in layout and wording.
- **First run stays on this Mac.** The onboarding wizard never offers cloud transcription.
- **One local model is always required as the backup**, so the app is never cloud-only. On macOS 26 and later that
  can be Apple Speech, which needs no downloaded model (see "Apple Speech as the backup" below).
- **No special handling for fields of unknown type.** A field KeyScribe cannot check counts as a normal field. Only a
  field macOS confirms is a password field keeps the take on this Mac, which is today's gate, unchanged.
- **Built regardless of the measurement.** No cloud model cleared the accuracy bar in `cloud_speech_findings.md`;
  the feature is built anyway because some users with accents prefer a cloud model. The other parts of the bar still
  decide which models are offered (see Guardrails, G6).

## What the user sees

### Choosing it

- **Speech Models** gets a pinned **Speech for dictation** card above the model list. It shows the current model
  ("Gemini · <model> (cloud)" or "<model> (on this Mac)"), the **Backup on this Mac**, and **Use On This Mac** whenever
  cloud is current.
- The list gains a **Cloud** section after **On This Mac** and before **Available to Download**, holding the user's
  cloud models and an **Add Cloud Model…** row. While cloud is current, the local model in use shows the status
  `Backup`. Exactly one model is Current.
- **Menu.** `Speech Model ▸` lists local models, a separator, then cloud models suffixed "(cloud)", and a disabled
  caption "Used for every dictation until you change it". Picking a cloud model switches to it.
- **Add Cloud Model** uses the Add AI Service chooser, a preview with one **Add** action, and editor order:
  Connection, Model, Test, Used by, Delete, with the same status words. It differs only where it must: the setup screen
  says the dictation audio is sent to the host it names, and the test sends a short speech clip built into the app and, if it returns text, a generated silent clip
  (never the user's voice). For Gemini and OpenAI the model comes from a short tested list (G6) rather than free entry and
  **Find models**; for an OpenAI-compatible service, such as a home Whisper server, the model name is typed, and the
  test is what qualifies it. A sign-in can be reused from an AI service.
- **AI Services** shows **Speech: <model>** beside **Rewrite: <model>** for a service used for both, each with its own
  readiness. **Used by** lists "Speech (every dictation)", "Unused" counts speech, and deleting the service warns that
  speech switches to the Backup.
- **First run** adds one line to the model step: "Hard for speech recognition to follow you? You can add a cloud model
  later in Speech Models." The Cloud section's empty state says the same thing.

### The backup

The Backup is the local model that was current before cloud was chosen; it can be changed from the cloud model's
detail, and each choice shows its memory fact so a low-memory Mac can pick Apple Speech. It transcribes the take when:

- the focused field is a confirmed password field, at the press or at release;
- the Mac has no network connection at all (a server on the user's own network is still tried when only the internet
  is down);
- the take is too long to upload;
- the request is refused, fails, or times out, or the user presses **Transcribe on this Mac**.

Picking a local model while a cloud model is current makes that local model Current, exactly as **Use On This Mac**
does. Deleting the Backup while other usable local models remain moves the Backup to the next one by today's rule, and
the delete message names the new Backup. While a cloud model is current, deleting the last usable local model is
blocked, and the delete action says why. On macOS 26 and later Apple Speech counts as usable where it covers the
Mac's language, so this block only applies on macOS 15, on a language Apple Speech does not cover, or when Apple
Speech failed its self-test. Press-time warm-up and the
Apple Speech stand-in stay as they are, so the Backup is ready.

### Disclosure

There is no consent step (owner's decision, Dec 19, see Decisions already taken). Adding a cloud model and picking it
is the agreement, as with an AI service. What the setup screen says instead: the real host; that every dictation's voice
is sent, including voice commands and agent requests; that redaction hides text only and cannot apply to audio; that
confirmed password fields stay on this Mac; that the provider's retention and pricing apply, with links; that speech
and rewrite are billed separately and an attempted upload may be billed even when the Mac's text is used; that each
dictation waits for the reply; and, for an `http` host, that the audio is not encrypted between this Mac and that host.
During a take the HUD names the host, and History records what was sent.

### During and after a take

- **Recording:** the badge `Cloud transcription · <host>` when upload is allowed at the press, also announced by VoiceOver.
  A take refused at the press stays local even if the refusal clears before release.
  Past the upload size cap, recording continues up to the local limit and the HUD says "On this Mac — too long to send".
- **After release:** the upload waits for the release-time password-field check, then shows "Sending audio to
  <host>…" and "Transcribing with <service>", or "Kept on this Mac — password field". Nothing is uploaded before a HUD
  state naming the destination has been shown.
- **Past the wait threshold:** a **Transcribe on this Mac** button cancels the request, discards any later reply, runs
  the Backup once on the same audio, and continues the take exactly once. The threshold is 3 s plus the encoded request
  body size divided by 425,000 bytes/s, including base64 where used. The dictation shortcut does not take this
  meaning; a press gets the busy cue.
- **Fallback note:** "Not sent — <reason>; transcribed on this Mac" or "Sent — may have been received; transcribed on
  this Mac", always closing with "<service> is still your speech model".
- **Cancel:** before sending starts, Escape behaves as today. After it starts, the HUD shows "Cancelled — audio sent to
  <host>" (or "may have been received") for a few seconds, and History, when on, keeps the entry without text but with
  its audio record.
- **History** reports two facts per take: **Audio** (Sent to <host> · 12 s / May have been received / Not sent —
  <reason>) and **Text from** (<cloud model>, <Backup> on this Mac, or No text). A take whose audio was sent or may
  have been received keeps its audio receipt even if no other History entry is written. The `Cloud transcription` badge appears only
  when audio was sent or may have been received. Badges and the Speech row come from one audio record. When a take is
  kept out of History, the HUD is the only disclosure, and the mode editor caption says so.
- **Status words:** the menu status line reads "Plain Dictation · Gemini (cloud)", idle status "Cloud speech ·
  <service>". The menu-bar glyph does not change.
- **Modes:** mode rows say "No cloud rewrite" instead of "On this Mac" while cloud speech is current, a line above Your
  Modes reads "Speech: <service> (cloud), every mode · Speech Models", and the summary card of every mode gains a Speech
  fact, "Your voice is sent to <service> to transcribe". Data sent with AI appears only for a mode with a rewrite
  (`Settings/ModeEditorView.swift:313-314`); there its redaction switch gains "This hides text only; your voice is
  sent as audio".
- **Cost:** no running total (the app ships no path that stores or sends usage). Pricing links sit on the setup screen
  and the model's detail; each History entry shows the seconds of audio sent.

### A downstream build

The feature is reached only through a seam that is nil by default and filled from an entry file, plus a `Feature` flag
that is off by default. A build that leaves the seam nil shows no Cloud section, no empty-state line, no first-run
line, and an unchanged menu; a copied config naming a cloud model shows "Cloud speech from another copy of <app> isn't
available in this build; using <model> on this Mac." A build that allows only its own proxy offers only the speech
option that proxy supports, names the proxy host on the setup screen and in the HUD, and shows "isn't allowed in this build" for
any other copied service. Copy uses `Branding.appName`.

## Architecture

### The seam (built in step 1)

`TranscriptSource` (`Sources/KeyScribe/Take/TranscriptSource.swift:74-76`) is the one way a take gets its raw
transcript: `acquire(_:modeSettled:release:)` takes the take's audio and returns `TranscriptOutcome` (`:34`) — the cleaned
raw text, heard speech but no text (with the model's name), a `TranscriptFailure`, or abandoned. `TranscriptFailure`
(`:41`) owns the failure wording, HUD action and usage failure, so a second source reports the same terminals. When the mode was not settled before transcription,
the controller settles it after `acquire` returns, so no source can skip that step. `OnDeviceTranscript`
(`Sources/KeyScribe/Take/OnDeviceTranscript.swift:30`) is the on-device source: load with retry and deadline, the
Apple Speech stand-in, transcription with empty-transcript recovery, WAV removal, and error mapping.
`DictationController` holds both sources (`DictationController.swift:56-57`, built at `:487-490`) and switches on the
outcome in `transcribeAndInsert` (`:1723`).

### The cloud source

- `CloudTranscript: TranscriptSource` wraps an `OnDeviceTranscript` as its backup and reports the same outcomes,
  including a heard-but-no-text outcome that carries a model name. It is not a `SpeechEngine`: the
  engine contract assumes local, offline engines (`Sources/KeyScribeKit/SpeechEngine.swift:3-12`), and warm-up,
  self-test and eviction must not reach the uploader. `EngineRegistry.construct` stops on an unknown id
  (`Sources/KeyScribe/Adapters/EngineRegistry.swift:100`), so a cloud model never enters `SpeechModelCatalog`.
- The controller holds both sources and chooses one per take at the press, from the app-wide setting, so the
  recording HUD can show the intended destination from the start.
- `acquire` takes what the upload needs and the on-device source ignores: the capture sample rate in `TakeAudio`
  (`DictationController.swift:1730`), and in `TakeRelease` (`Take/TranscriptSource.swift:28`) the release-time
  password-field check (started at `DictationController.swift:1741`, awaited after the transcript at `:1775`) and the
  take lease (`lease`, `:2044`; `TakeLease.stillWanted`, `Take/TakeLease.swift:20`), checked
  immediately before the request starts. `beginActing` stays for insertion. Awaiting the release-time check before
  the upload costs cloud takes one bounded AX walk, plus any snapshot adoption or mode probe still running (a browser
  URL probe is bounded at 0.6 s). On-device takes overlap the AX walk with transcription, and the mode settle too when
  the take carries no recognition bias. A source that
  uploads settles the mode and the press-time field read first (`settleModeAndTarget`) when `acquire` is called with
  `modeSettled: false`; the controller's own settle after `acquire` protects the rewrite, not the upload.
- The controller builds both sources at init, with the cloud uploader injected. When a source returns heard text
  before the mode settles, the controller settles it after `acquire`, so routing uses the resolved mode.
- **Request shapes**, as measured (`corpus/accents/cloud.py:131-148`, parsed at `:171-181`): OpenAI-style multipart
  `POST /v1/audio/transcriptions` with `file`, `model`, `response_format=json`; Gemini's transcription model through
  `POST /v1beta/interactions` with the audio inline (base64) and `store: false`. The take's WAV is 32-bit float
  (`Sources/KeyScribe/Adapters/AudioCapture.swift:458-462`), so the uploader encodes 16-bit PCM WAV at the session
  rate. The size cap is per request shape: the provider's byte limit over the encoded bytes per second (rate × 2,
  times 4/3 for base64), and it feeds the recording HUD; the 900 s backstop
  (`Sources/KeyScribeKit/RecordingLimit.swift:4`) is unchanged.
- **Transport:** reuse the credential lookup (Keychain `key_ref` or `token_command`,
  `Sources/KeyScribe/Adapters/ProviderTransport.swift:162-172`), not `send` (`:196-210`), which retries connection loss
  and 408/409/429/5xx (`:280`). One attempt; redirects refused outright (today same-origin redirects are allowed,
  `:95`); "may have been received" starts when the take calls the uploader, regardless of body progress. Errors reduce to
  the status code: `ProviderTransportError.http` keeps the provider body (`:8`). Abandoning the take cancels the
  URLSession task.
- **Empty reply on speech:** when the voice-activity check heard speech and the service returned nothing, the take gets
  one Backup attempt. The on-device trim-and-retry never runs remotely.
- **Preconnect:** the speed measurement assumed a connection already open. A content-free HEAD to the speech host
  during recording, once the field read has settled and found no password field, as today's rewrite preconnect does (`DictationController.swift:1551-1558`,
  `HTTPLLMClient.preconnect`, `Sources/KeyScribe/Adapters/HTTPLLMClient.swift:33-46`), uses the uploader's session
  and does not look up credentials.

### Configuration

- The app-wide choice lives beside the engine id in `Settings.STT` (`Sources/KeyScribeKit/Settings.swift:98-99`) as a
  connection id plus a model id (`[stt.cloud]`, `CloudSpeechChoice`), decoded additively with no `schema_version`
  bump: settings has no migration steps, and a bump would make an older release refuse the whole file. Credentials stay in `connections.toml` and
  Keychain; `Connection` keeps one rewrite `model` (`Sources/KeyScribeKit/Connections.swift:4-8`), so the speech model
  is stored with the speech choice, not on the connection. A service used only for speech has no rewrite model, which
  `Connection.configIssue` reports as `.missingModel` today (`Connections.swift:172-176`): the speech path checks the
  connection with its own speech check, and AI Services shows such a service as "Rewrite: not set", not as broken.
- `http` is already accepted by `UserInputValidation.endpointIssue`
  (`Sources/KeyScribeKit/UserInputValidation.swift:71-78`); the setup screen carries the warning.
- **Downstream seam:** a nil-by-default property on `AppDelegate`, like `usage` (`Sources/KeyScribe/AppDelegate.swift:78`)
  and `updater`, filled in `Sources/KeyScribeMain/main.swift`, which only upstream's targets compile
  (`App/project.yml:25,40`); a downstream target brings its own entry file (`App/template.yml:13`). A swapped
  `AIServiceCatalog.permits` pins a proxy's provider and origin (`scripts/catalog-contract/AIServiceCatalog.swift:29-32`),
  and the speech send checks `permits` itself, since `Connection.configIssue(permits:)` (`Connections.swift:172-173`)
  is only called where a caller chooses to.
- **Feature flag:** `Feature.cloudTranscription` (`cloud_transcription`), off by default, listed in `Feature.allCases`
  since S3 and shown in Experimental features only when the seam is set; retired after release as
  `docs/development/areas/feature-flags.md` describes.
- **No recognition bias** to a cloud model in v1: dictionary terms would be a new kind of content leaving the Mac. The
  local dictionary text stage still runs.

### Password fields

Today's gate is reused as is: a confirmed password field at the press or at release makes the take local
(`securePolicyApplied`, `DictationController.swift:1575-1578`, reading `targetMayHoldSecureText`, `:2076-2078`;
`Mode.localOnlyForSecureField`, `Sources/KeyScribeKit/Mode.swift:463-468`). Step 2 awaits the release-time check
before the upload instead of after the transcript.

## S1 as built (2026-12-19)

Where S1 differs from the sections above, this list wins.

- **Consent** was dropped by the owner before S1; nothing stores or checks it (see Decisions already taken).
- **Invariants:** `AGENTS.md` names the upload as an allowed content-carrying call in S1, since the code that makes it
  ships here; the user docs stay for S4.
- **Gate order** in `CloudTranscript.acquire`: settle the mode and press-time field read, await the release-time
  password-field probe (started at release for a cloud take), run `CloudTranscriptionPolicy` with the credential
  assumed ready, look the credential up only for a take the policy allows and check again, encode, draw
  "Sending audio to <host>…" through `HUDChannel`, then check the lease immediately before the request. A take whose
  sending line was replaced before the request (a pending voice-command choice) uses the Backup, so audio never leaves
  without the host on screen.
- **Backup paths:** every refusal, an upload failure, an empty reply, and a take whose microphone stopped (a truncated
  take is never uploaded; it keeps today's truncated-capture outcome). A cancelled or replaced take is abandoned.
  Confirmed silence still ends before either source runs.
- **Uploader:** one attempt, every redirect refused, a 3 s connect watchdog and an overall deadline of
  20 s + half the audio length, errors that carry only a kind, a status and whether the body started. The path monitor
  starts when the controller is given the uploader (only in the app process), and a take before its first update
  counts as offline (Backup). The reported "body started" lags the socket (it comes from `didSendBodyData`), so S2
  must not use it alone to say "Not sent".
- **Size caps:** 25 MiB for the OpenAI-style file and a 20 MB inline Gemini request, less 64 KiB headroom, over 16-bit
  PCM at the capture rate (base64 for Gemini).
- **Seam and dev check:** `AppDelegate.cloudSpeech` is nil by default and only `main.swift` builds the uploader. It also
  hands it to `DevCLI`, whose `--cloud-transcribe <wav> --connection <id> --model <name>` (development builds only)
  sends one clip through the uploader and prints the text, outside the take policy. Dry-run and scripted takes stay
  refused by the policy.
- **Live check, 2026-12-19:** `gemini-transcribe-1` returned "The quick brown fox jumps over the lazy dog." for the
  shipped `Resources/model-selftest.wav` (2.5 s) and nothing for 2 s of silence. `gpt-transcribe` was not checked live:
  the stored OpenAI key is refused by OpenAI itself (401, also on `/v1/models`).
- **Injection:** the controller takes the uploader (`CloudSpeechTranscribing`), not the two sources; the no-send tests
  drive both sources through a spy uploader.
- **Still open for S2:** History and the diagnostics record name the local engine for a cloud take; the recording HUD
  does not yet name the host.

## S2 as built (2026-12-20)

Where S2 differs from the sections above, this list wins.

- **One record per take:** `SpeechAudio` (fate, host, seconds of audio, reason, service, model, which source wrote the
  text) on `HistoryEntry` and `DictationRecord`; a take whose speech model is not cloud has none. Every user-facing
  label it produces, and every cloud-speech line on the HUD, comes from `DataBoundary`; the History rows are
  `audioLabel` and `textFromLabel`, replacing S1's `speechLabel`.
- **The press decides:** the static policy runs at the press. A take it refuses shows no badge and never uploads, even
  if the cause clears before release; one past the size cap while recording keeps "On this Mac — too long to send".
- **Receipts:** the History write marks the take as recorded; when a take whose audio was sent or may have been
  received ends without an entry, `finish` writes an audio-only one (no text), its outcome taken from how the take
  ended, under the same rules as any entry: History on, the mode not excluded, no password field. Every cancel after the request started shows the cancel receipt.
- **Wait threshold** (answers the open question on the wait before **Transcribe on this Mac** for commands and agent
  requests): 3 s plus the request body bytes over 425,000 B/s, the same for dictation, voice commands and agent takes.
  3 s is the speed bar's p90 cap and about 4 times the offered models' p90 as measured 2026-12-18
  (`cloud_speech_findings.md`); the byte term assumes an uplink of about 3.4 Mbps at any capture rate.
- **Live check, 2026-12-20:** `gemini-transcribe-1` returned "The quick brown fox jumps over the lazy dog." for
  `Resources/model-selftest.wav` through the uploader as built in S2. `gpt-transcribe` is still unchecked live (the
  stored OpenAI key is refused by OpenAI).
- **Left for S3:** everything under "Status words" and "Modes" in "During and after a take": the menu status line,
  idle status, mode rows, the speech line above Your Modes, the summary card's Speech fact, the redaction caption, and
  the mode editor's History caption.

## S3 and S4 as built (2026-12-20)

Where S3 and S4 differ from the sections above, this list wins.

- **Storage:** `[stt] cloud_models` lists the user's cloud models, one per AI-service connection, beside S1's current
  choice `[stt] cloud`; a current choice missing from the list counts as listed. Decoded additively, no
  `schema_version` bump.
- **Typed models qualify by test:** an OpenAI-compatible model name is an in-memory draft until Test Connection passes
  (the bundled speech clip returns text, then a generated two-second silent clip returns nothing); only then is it
  saved. The silent clip is not sent when the speech clip fails. Offered models save directly.
- **The destination is the edit:** an in-app edit that changes a connection's provider or Base URL removes its cloud
  model and, if current, switches speech to the Backup; a typed model's name stays as the draft for a new test. A
  name-only or key-only edit keeps it. Deleting a connection removes its cloud model whether or not the feature is
  available. Both editors warn under the destination fields. No tested endpoint is stored; out-of-app edits
  are used as written, and newly created connections cannot reuse an id still named by speech settings.
- **Local selection and Backup protection:** picking a local model clears the saved cloud choice. While a cloud model is
  current, the last usable Backup cannot be deleted. While the feature is unavailable, nothing is current, so that
  delete goes ahead with the on-device wording and the saved choice stays. A press whose Backup is not usable is
  refused before recording, whether or not a cloud model is current ("Cloud speech needs a backup model on this Mac"
  while one is, "The selected speech model is not installed" otherwise), so no state of the saved choice sends audio
  without a Backup.
- **Delete Cloud Model** also removes its sign-in only when no mode uses it and it has no rewrite model.
- **Menu:** cloud items whose setup is incomplete are disabled; the menu and the Settings button share one check.
- **Without the seam** nothing cloud shows, the Experimental toggle included, and the usage settings snapshot omits the
  flag. The plan's "isn't available in this build" notice for a copied config was dropped: a build without the seam
  shows nothing.
- **Usage schema:** `UsageEvent.schemaVersion` 5, since the settings snapshot can now report the new feature id.
- **Wording added beyond the plan:** the Speech fact also appears on Plain Dictation's header card, and the redaction
  and History captions also appear in the Agent and Voice Commands editors, since those takes use the cloud choice too.
- **S2 follow-ups:** an audio-only History entry gives a user-facing reason (diagnostics keep theirs); a help card after
  an upload is summarized as "Help shown"; cancelled voice commands stay recorded as cancelled, since the runner
  reports "Cancelled. Nothing ran."
- **Catalog contract (G5):** the stand-in catalog test refuses cloud speech for Gemini, OpenAI and an off-proxy
  OpenAI-compatible server, both in `CloudTranscriptionPolicy` and in `speechConfigIssue`.
- **Live check, 2026-12-20:** in KeyScribeDev, Test Connection on `gemini-transcribe-1` returned "Connection works".
  `gpt-transcribe` is still unchecked live.

## Apple Speech as the backup (checked 2026-12-20)

Rick asked (card 944) whether every supported Mac has Apple speech recognition, so a cloud model could be the only
configured model with Apple Speech as the automatic backup.

- **macOS 26 and later: already so.** The Apple Speech engine uses `SpeechAnalyzer` with `SpeechTranscriber`, falling
  back to `DictationTranscriber` (`Adapters/AppleEngine.swift`); both exist only on macOS 26. Its catalog entry is
  system-managed, so `SpeechModelSet` counts it as usable without a download and never as the last deletable model,
  where it covers the system language (below).
  Deleting the last downloaded Backup while cloud is current therefore makes Apple Speech the Backup, and the delete
  message names it. Its language files install from Apple's servers through `AssetInventory`, in the background;
  a take whose Backup still lacks them while offline fails as "Could not load the speech model".
- **Locales (macOS 27.0.1, this Mac):** `SpeechTranscriber` covers 45 locales and `DictationTranscriber` 54. A
  system language outside both (Bulgarian or Estonian, for example) has no Apple Speech. Shortly after launch the
  app checks `Locale.current`, the language the engine asks for, against both lists
  (`EngineRegistry.withdrawAppleSpeechIfLanguageUncovered`); outside both, Apple Speech leaves the catalog, so it is
  not usable, not offered, and not the Backup, and an active Apple Speech hands over and saves the replacement as
  launch does for a saved model this Mac can't run. If either list comes back empty, Apple Speech stays as before.
- **macOS 15: not available.** The minimum is macOS 15 (`Package.swift`), where neither API exists and
  `EngineRegistry.availableCatalog` leaves Apple Speech out. The older `SFSpeechRecognizer` would need a new engine,
  the Speech Recognition permission (the app declares none), and on-device support that depends on Dictation
  languages the user downloads in System Settings; the app cannot download them. The rule stays: on macOS 15 a
  downloaded model is required while cloud is current.

## Guardrails as checks

- **G1. One pure policy, table-tested.** `CloudTranscriptionPolicy.allows(...)` denies the upload when any of these
  holds: the seam is nil or the flag is off; a confirmed password field at the
  press or at release; the voice-activity check did not run or heard no speech (it fails open for local engines; cloud
  must not); the take is over the size cap; the connection fails `permits`; the provider is not a speech-capable one;
  the Mac has no network connection; the take is a dry run or scripted. It is evaluated after the mode and the
  press-time field read have settled, after the release-time field check and the credential lookup, with `stillWanted()` checked immediately before the request.
- **G2. No-send tests with a transport spy.** Zero requests for: a confirmed password field at the press, and one that
  takes focus mid-recording; cancel at each stage (`cancel`, `DictationController.swift:2461-2475`); a stale take; a
  voice-activity check that did not run; dry-run and scripted takes; a nil seam with a hand-edited config; a redirect; a password field the press-time read confirms only after release, on a take whose mode was not
  settled before transcription; and any request before a HUD state naming the destination.
- **G3. Source pins** (`SourceRule`, `Tests/KeyScribeKitTests/SourceInvariants.swift`): uploader construction only in
  the composition root; `multipart/form-data` only in the uploader; no `URLSession` speech request outside it.
- **G4. Disclosure tests.** No take whose record says sent renders "On this Mac" in the HUD or History; an entry with no
  audio record still renders "On this Mac". `DataBoundary` (`Sources/KeyScribeKit/DataBoundary.swift:27-34,64-77`)
  and its `audioLabel` and `textFromLabel` (read by the History detail rows, `HistoryController.swift:1623-1624`) take
  the audio record as their one source.
- **G5. Catalog contract.** `make check-catalog-contract` asserts that under the restrictive stand-in a speech
  connection off the proxy origin is refused at send.
- **G6. Logs and model checks.** Request bodies, audio and provider error bodies are never logged; the
  `takeErrorsLogPrivately` rule (`SourceInvariants.swift:56-61`) already covers `Sources/KeyScribe/Take/`, where the
  cloud source lives. A listed Gemini or OpenAI model is offered only if it invented nothing on the silence and noise
  clips and met the speed bar in `cloud_speech_findings.md`. As measured 2026-12-18 that is `gemini-transcribe-1` and
  `gpt-transcribe`: the general Gemini models and `gpt-4o-transcribe` invented text, and `gpt-4o-mini-transcribe` is
  scheduled to shut down on 2027-02-26. Each listed model is swept again before a release that offers it. A typed
  OpenAI-compatible model can become current only after its test returns text for the speech clip and nothing for the
  silent clip.

## Touch points

| Area | Where (checked 2026-12-19) |
|---|---|
| Transcript seam | `Take/TranscriptSource.swift:50-53`; `Take/OnDeviceTranscript.swift:45`; `DictationController.swift:1647-1675` |
| Release-time password check | `DictationController.swift:1654`, `:1680-1684` |
| Recording limit and countdown | `startRecordingLimit`, `commitAtRecordingLimit`, `DictationController.swift:1054-1066` |
| Rewrite preconnect | `maybePreconnect`, `DictationController.swift:1551-1558`; `Adapters/HTTPLLMClient.swift:33-46` |
| HUD rename across states | `renameTranscribingHUD`, `DictationController.swift:1594-1601` |
| HUD states | `HUDState.recording`, `.loadingModel`, `.transcribing`, `HUD/HUDPresenting.swift:132-135` |
| Cancel | `DictationController.swift:2461-2475` |
| Transport | `Adapters/ProviderTransport.swift:8`, `:92`, `:104-121`, `:162-172`, `:196-210`, `:280` |
| Speech Models pane | `Settings/SpeechModelsView.swift:44-53` (delete message), `:62-71` (sections), `:81-82` (Keep speech recognition ready), `:205`, `:304` (Current) |
| Menu | `MenuBarController.setSpeechModels`, `MenuBarController.swift:262-280`; pick at `:428-431`, wired at `AppDelegate.swift:399` |
| AI Services | `Settings/AIServiceSettingsView.swift:4` (`ConnectionTester`), `:319` (save in place), `:422` (Unused), `:434` (Add AI Service…), `:456-470` (delete dialog), `:537` (`AddAIServiceChooser`), `:804` (`AIServiceStarterPreview`); `Settings/AIConnectionDraftEditor.swift:110` (Used by), `:140` (Test) |
| Data boundary and History | `KeyScribeKit/DataBoundary.swift` (`badges`, `audioLabel`, `textFromLabel`); `HistoryEntry.dataBoundaryLabels`, `KeyScribeKit/HistoryEntry.swift:317`; `HistoryController.swift:1623-1624` |
| Mode editor and rows | `Settings/ModeEditorView.swift:315-337` (Data sent with AI); `Settings/ModesSettingsView.swift:262`, `:384` |
| First run | `FirstRun/FirstRunView.swift:80` (model step) |
| Settings schema | `KeyScribeKit/Settings.swift:98-99` |
| Connection and validation | `KeyScribeKit/Connections.swift:4-8`, `:16-18`, `:172-173`; `KeyScribeKit/UserInputValidation.swift:71-78` |
| Downstream seam | `AppDelegate.swift:78`; `KeyScribeMain/main.swift`; `App/project.yml:25,40`; `App/template.yml:13`; `scripts/catalog-contract/AIServiceCatalog.swift:28-31` |
| Invariants | `AGENTS.md:16-17` (both STT invariants), `:21` (content-carrying calls are only BYOK LLM calls; the upload is a new one, and the preconnect exception widens); `docs/development/design.md:19`, `:41`, `:56`; `docs/development/roadmap.md:38` |
| User docs and promises | `README.md:3`, `:53`, `:111`; `PRIVACY.md:11`, `:21-23`; `FAQ.md:64`, `:71`; `docs/getting_started.md:214`, `:458`; the site pages under `docs/` (grep them for on-device promises) |
| UI specs | `docs/development/ui_design.md:89`, `:1414`, `:1427`, `:1470`, `:3054`; `docs/development/ui_components.md:116`, `:131` |

## Phases

Each phase lands on its own and keeps the app shippable; the flag stays off until the last.

| Phase | Work | Lines (estimate) |
|---|---|---|
| S1 Core (built) | Policy (G1); uploader with both request shapes, one attempt, size cap, status-only errors; `CloudTranscript` with Backup fallback and the release-time check before upload; `Settings.STT` speech choice; seam and flag; source pins (G3); no-send spy tests (G2); the dev check `--cloud-transcribe` | ~800 code, ~930 test (as built) |
| S2 Take experience (built) | HUD destination on recording (the sending state exists from S1); Transcribe on this Mac; upload cap during recording; cancel receipt; History audio record through `DataBoundary` (G4) and the model the text came from; "may have been received" measured from the request start, not from `didSendBodyData`; speech-host preconnect | ~910 code, ~830 test (as built) |
| S3 Settings (built) | Speech for dictation card and Cloud section; Add Cloud Model mirroring Add AI Service; Send Test Clip (calls the uploader the way `--cloud-transcribe` does); the setup screen's disclosure; menu entries and caption; AI Services speech lines, Used by, Unused, delete warning; Backup delete block; first-run line; downstream notices; the status words and mode wording left from S2 (S2 as built); list the flag in `Feature.allCases` | ~1,870 code, ~710 test (as built) |
| S4 Docs (built) | The invariants, user docs and site pages, and specs in Touch points; config_schema; catalog contract (G5) | ~480 (as built) |

S3 and S4 came in at about 3,060 changed lines against about 1,600 estimated. The Add Cloud Model editor reused
the AI service editor through a speech presentation, AI Services needed separate speech and rewrite lines and status,
and the first review found that a saved cloud choice outlived edits and deletes of its connection, whose fix and tests
added about 440 lines. As with S1 and S2, the tests grew with the orderings they cover.

## Open questions

- Does the proxy a downstream build uses accept audio uploads?
