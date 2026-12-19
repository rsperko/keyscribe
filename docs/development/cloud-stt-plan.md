# Cloud transcription — build plan

The plan for opt-in cloud transcription: the user picks a cloud speech model, and every dictation's audio goes to it,
with an on-device model as the backup. Nothing in this file is built yet. Step 1, which moved "acquire the raw
transcript" out of `DictationController` behind a seam, is done; this file is the plan for step 2, the feature itself.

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
- **A home Whisper server counts as cloud** and may use plain `http`. Its consent screen says the audio is not encrypted
  between this Mac and that host.
- **Add Cloud Model mirrors Add AI Service** in layout and wording.
- **First run stays on this Mac.** The onboarding wizard never offers cloud transcription.
- **One local model is always required as the backup**, so the app is never cloud-only.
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
- The list gains a **Cloud** section first, holding the user's cloud models and an **Add Cloud Model…** row; **On This
  Mac** and **Available to Download** follow. While cloud is current, the local model in use shows the status
  `Backup`. Exactly one model is Current.
- **Menu.** `Speech Model ▸` lists local models, a separator, then cloud models suffixed "(cloud)", and a disabled
  caption "Used for every dictation until you change it". Picking a cloud model the user has not agreed to opens its
  consent sheet instead of switching.
- **Add Cloud Model** uses the Add AI Service chooser, read-only preview with one **Add** action, and editor order:
  Connection, Model, Test, Used by, Delete, with the same status words. It differs only where it must: consent comes
  before the first send, the test sends a short clip that ships with the app (never the user's voice), and the model
  comes from a short tested list rather than free entry and **Find models**. A sign-in can be reused from an AI service.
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
- the destination is not agreed to;
- the take is too long to upload;
- the request is refused, fails, or times out, or the user presses **Transcribe on this Mac**.

While a cloud model is current, deleting the last usable local model is blocked, and the delete action says why (a
small model such as Apple Speech is enough). Press-time warm-up and the Apple Speech stand-in stay as they are, so the
Backup is ready.

### Consent

One activation rule covers every way the destination can change: dictation audio goes only to a destination (normalized
origin and model) the user has agreed to. Consent is asked when a cloud model is added (before its test clip is sent),
when an unapproved one is picked in Settings or the menu, and when an AI service edit changes a speech destination's
origin (the save offers **Agree** or **Use On This Mac for speech**). A hand-edited or imported config uses the Backup
until reviewed, and the card shows **Review…**. Consent is never asked mid-take.

The sheet states the real host; that every dictation's voice is sent, including voice commands and agent requests;
that redaction hides text only and cannot apply to audio; that confirmed password fields stay on this Mac; that the
provider's retention and pricing apply, with links; that speech and rewrite are billed separately and an attempted
upload may be billed even when the Mac's text is used; that each dictation waits for the reply; and, for an `http`
host, that the audio is not encrypted between this Mac and that host.

### During and after a take

- **Recording:** the badge `Cloud transcription · <host>`, unless a password field was already confirmed at the press.
  Past the upload size cap, recording continues up to the local limit and the HUD says "On this Mac — too long to send".
- **After release:** the upload waits for the release-time password-field check, then shows "Sending audio to
  <service>…" and "Transcribing with <service>", or "Kept on this Mac — password field". Nothing is uploaded before a HUD
  state naming the destination has been shown.
- **Past the wait threshold:** a **Transcribe on this Mac** button cancels the request, discards any later reply, runs
  the Backup once on the same audio, and continues the take exactly once. The dictation shortcut does not take this
  meaning; a press gets the busy cue.
- **Fallback note:** "Not sent — <reason>; transcribed on this Mac" or "Sent — may have been received; transcribed on
  this Mac", always closing with "<service> is still your speech model".
- **Cancel:** before sending starts, Escape behaves as today. After it starts, the HUD shows "Cancelled — audio sent to
  <host>" (or "may have been received") for a few seconds, and History, when on, keeps the entry without text but with
  its audio record.
- **History** reports two facts per take: **Audio** (Sent to <host> · 12 s / May have been received / Not sent —
  <reason>) and **Text from** (<cloud model>, or <Backup> on this Mac). The `Cloud transcription` badge appears only
  when audio was sent or may have been received. Badges and the Speech row come from one audio record. When a take is
  kept out of History, the HUD is the only disclosure, and the mode editor caption says so.
- **Status words:** the menu status line reads "Plain Dictation · Gemini (cloud)", idle status "Cloud speech ·
  <service>". The menu-bar glyph does not change.
- **Modes:** mode rows say "No cloud rewrite" instead of "On this Mac" while cloud speech is current, a line above Your
  Modes reads "Speech: <service> (cloud), every mode · Speech Models", the summary card gains a Speech fact, and Data
  sent with AI gains "Your voice is sent to <service> to transcribe; this hides text only".
- **Cost:** no running total (the app ships no path that stores or sends usage). Pricing links sit in the consent sheet
  and the model's detail; each History entry shows the seconds of audio sent.

### A downstream build

The feature is reached only through a seam that is nil by default and filled from an entry file, plus a `Feature` flag
that is off by default. A build that leaves the seam nil shows no Cloud section, no empty-state line, no first-run
line, and an unchanged menu; a copied config naming a cloud model shows "Cloud speech from another copy of <app> isn't
available in this build; using <model> on this Mac." A build that allows only its own proxy offers only the speech
option that proxy supports, names the proxy host in consent and the HUD, and shows "isn't allowed in this build" for
any other copied service. Copy uses `Branding.appName`.

## Architecture

### The seam (built in step 1)

`TranscriptSource` (`Sources/KeyScribe/Take/TranscriptSource.swift:53-55`) is the one way a take gets its raw
transcript: `acquire(_:modeSettled:)` takes the take's audio and returns `TranscriptOutcome` — the cleaned raw text, a
`TranscriptFailure`, or abandoned. `TranscriptFailure` (`TranscriptSource.swift:17-50`) owns the failure wording, HUD
action and usage failure, so a second source reports the same terminals. `OnDeviceTranscript`
(`Sources/KeyScribe/Take/OnDeviceTranscript.swift:30-238`) is the on-device source: load with retry and deadline, the
Apple Speech stand-in, transcription with empty-transcript recovery, WAV removal, and error mapping.
`DictationController` holds the source (`DictationController.swift:55`, built at `:461`) and switches on the outcome
in `transcribeAndInsert` (`:1647-1670`).

### The cloud source

- `CloudTranscript: TranscriptSource` wraps an `OnDeviceTranscript` as its backup. It is not a `SpeechEngine`: the
  engine contract assumes local, offline engines (`Sources/KeyScribeKit/SpeechEngine.swift:3-12`), and warm-up,
  self-test and eviction must not reach the uploader. `EngineRegistry.construct` stops on an unknown id
  (`Sources/KeyScribe/Adapters/EngineRegistry.swift:100`), so a cloud model never enters `SpeechModelCatalog`.
- The controller chooses the source at the press, from the app-wide setting and the consent record, so the recording
  HUD can show the intended destination from the start.
- `acquire` gains what the upload needs and the on-device source ignores: the release-time password-field check (today
  started at `DictationController.swift:1654` and awaited only after the transcript, `:1675-1679`), the capture sample
  rate (`:971`), and the take lease (`lease`, `:1942`; `TakeLease.stillWanted`, `Take/TakeLease.swift:20`), checked
  immediately before the request starts. `beginActing` stays for insertion.
- **Request shapes**, as measured (`corpus/accents/cloud.py:131-148`, parsed at `:171-181`): OpenAI-style multipart
  `POST /v1/audio/transcriptions` with `file`, `model`, `response_format=json`; Gemini's transcription model through
  `POST /v1beta/interactions` with the audio inline and `store: false`. Audio is 16-bit PCM WAV at the session rate.
  The size cap is computed from bytes (seconds × rate × 2) and feeds the recording HUD; the 900 s backstop
  (`Sources/KeyScribeKit/RecordingLimit.swift:4`) is unchanged.
- **Transport:** reuse the credential lookup (Keychain `key_ref` or `token_command`,
  `Sources/KeyScribe/Adapters/ProviderTransport.swift:162-172`), not `send` (`:196-210`), which retries connection loss
  and 408/409/429/5xx (`:280`). One attempt; redirects refused outright (today same-origin redirects are allowed,
  `:92`); "may have been received" comes from `ConnectWatch` seeing the body start (`:104`, `:121`). Errors reduce to
  the status code: `ProviderTransportError.http` keeps the provider body (`:8`). Abandoning the take cancels the
  URLSession task.
- **Empty reply on speech:** when the voice-activity check heard speech and the service returned nothing, the take gets
  one Backup attempt. The on-device trim-and-retry never runs remotely.
- **Preconnect:** the speed measurement assumed a connection already open. A content-free HEAD to the speech host at the
  press, under the same password-field gate as today's rewrite preconnect (`DictationController.swift:1551-1558`,
  `HTTPLLMClient.preconnect`, `Sources/KeyScribe/Adapters/HTTPLLMClient.swift:33-46`), needs the AGENTS.md exception
  widened to name it.

### Configuration

- The app-wide choice lives beside the engine id in `Settings.STT` (`Sources/KeyScribeKit/Settings.swift:98-99`) as a
  connection id plus a model id, with a migration for `schema_version`. Credentials stay in `connections.toml` and
  Keychain; `Connection` keeps one rewrite `model` (`Sources/KeyScribeKit/Connections.swift:4-8`), so the speech model
  is stored with the speech choice, not on the connection.
- **Consent is stored outside the config files**, keyed by normalized origin and model, so a copied or hand-edited
  config cannot carry an agreement.
- `http` is already accepted by `UserInputValidation.endpointIssue`
  (`Sources/KeyScribeKit/UserInputValidation.swift:71-78`); the consent sheet carries the warning.
- **Downstream seam:** a nil-by-default property on `AppDelegate`, like `usage` (`Sources/KeyScribe/AppDelegate.swift:78`)
  and `updater`, filled in `Sources/KeyScribeMain/main.swift`, which only upstream's targets compile
  (`App/project.yml:25,40`); a downstream target brings its own entry file (`App/template.yml:13`). A swapped
  `AIServiceCatalog.permits` pins a proxy's provider and origin (`scripts/catalog-contract/AIServiceCatalog.swift:28-31`),
  and the speech send checks `permits` itself, since `Connection.configIssue(permits:)` (`Connections.swift:172-173`)
  is only called where a caller chooses to.
- **Feature flag:** a `static let` on `Feature` (`Sources/KeyScribeKit/Features.swift:16`), off by default.
- **No recognition bias** to a cloud model in v1: dictionary terms would be a new kind of content leaving the Mac. The
  local dictionary text stage still runs.

### Password fields

Today's gate is reused as is: a confirmed password field at the press or at release makes the take local
(`securePolicyApplied`, `DictationController.swift:1575-1578`, reading `targetMayHoldSecureText`, `:2071-2073`;
`Mode.localOnlyForSecureField`, `Sources/KeyScribeKit/Mode.swift:463-468`). Step 2 awaits the release-time check
before the upload instead of after the transcript.

## Guardrails as checks

- **G1. One pure policy, table-tested.** `CloudTranscriptionPolicy.allows(...)` denies the upload when any of these
  holds: the seam is nil or the flag is off; no consent for this origin and model; a confirmed password field at the
  press or at release; the voice-activity check did not run or heard no speech (it fails open for local engines; cloud
  must not); the take is over the size cap; the connection fails `permits`; the provider is not a speech-capable one;
  the Mac has no network connection; the take is a dry run or scripted. It is evaluated after the release-time field
  check and the credential lookup, with `stillWanted()` checked immediately before the request.
- **G2. No-send tests with a transport spy.** Zero requests for: a confirmed password field at the press, and one that
  takes focus mid-recording; cancel at each stage (`cancel`, `DictationController.swift:2456-2470`); a stale take; a
  voice-activity check that did not run; dry-run and scripted takes; a nil seam with a hand-edited config; a redirect;
  missing consent; and any request before a HUD state naming the destination.
- **G3. Source pins** (`SourceRule`, `Tests/KeyScribeKitTests/SourceInvariants.swift`): uploader construction only in
  the composition root; `multipart/form-data` only in the uploader; no `URLSession` speech request outside it.
- **G4. Disclosure tests.** No take whose record says sent renders "On this Mac" in the HUD or History; an entry with no
  audio record still renders "On this Mac". `DataBoundary` (`Sources/KeyScribeKit/DataBoundary.swift:27-34,64-77`)
  and its `speechLabel` (`:93-96`, read by `HistoryController.swift:1622`) take the audio record as their one source.
- **G5. Catalog contract.** `make check-catalog-contract` asserts that under the restrictive stand-in a speech
  connection off the proxy origin is refused at send.
- **G6. Logs and model checks.** Request bodies, audio and provider error bodies are never logged; the
  `takeErrorsLogPrivately` rule (`SourceInvariants.swift:56-61`) already covers `Sources/KeyScribe/Take/`, where the
  cloud source lives. A model is offered only if it invented nothing on the silence and noise clips and met the speed
  bar in `cloud_speech_findings.md`; as measured 2026-12-18 the general Gemini models and `gpt-4o-transcribe` invented
  text, and `gpt-4o-mini-transcribe` is scheduled to shut down on 2027-02-26. Each offered model is swept again before a
  release that offers it.

## Touch points

| Area | Where (checked 2026-12-19) |
|---|---|
| Transcript seam | `Take/TranscriptSource.swift:53-55`; `Take/OnDeviceTranscript.swift:45`; `DictationController.swift:1647-1670` |
| Release-time password check | `DictationController.swift:1654`, `:1675-1679` |
| Recording limit and countdown | `startRecordingLimit`, `commitAtRecordingLimit`, `DictationController.swift:1054-1066` |
| Rewrite preconnect | `maybePreconnect`, `DictationController.swift:1551-1558`; `Adapters/HTTPLLMClient.swift:33-46` |
| HUD rename across states | `renameTranscribingHUD`, `DictationController.swift:1594-1601` |
| HUD states | `HUDState.recording`, `.loadingModel`, `.transcribing`, `HUD/HUDPresenting.swift:132-135` |
| Cancel | `DictationController.swift:2456-2470` |
| Transport | `Adapters/ProviderTransport.swift:8`, `:92`, `:104-121`, `:162-172`, `:196-210`, `:280` |
| Speech Models pane | `Settings/SpeechModelsView.swift:44-53` (delete message), `:62-71` (sections), `:81-82` (Keep speech recognition ready), `:205`, `:304` (Current) |
| Menu | `MenuBarController.setSpeechModels`, `MenuBarController.swift:262-280`; pick at `:428-431`, wired at `AppDelegate.swift:399` |
| AI Services | `Settings/AIServiceSettingsView.swift:4` (`ConnectionTester`), `:319` (save in place), `:422` (Unused), `:434` (Add AI Service…), `:456-470` (delete dialog), `:537` (`AddAIServiceChooser`), `:804` (`AIServiceStarterPreview`); `Settings/AIConnectionDraftEditor.swift:110` (Used by), `:140` (Test) |
| Data boundary and History | `KeyScribeKit/DataBoundary.swift:27-34`, `:64-77`, `:93-96`; `HistoryEntry.dataBoundaryLabels`, `KeyScribeKit/HistoryEntry.swift:317`; `HistoryController.swift:1622` |
| Mode editor and rows | `Settings/ModeEditorView.swift:315-337` (Data sent with AI); `Settings/ModesSettingsView.swift:262`, `:384` |
| First run | `FirstRun/FirstRunView.swift:80` (model step) |
| Settings schema | `KeyScribeKit/Settings.swift:98-99` |
| Connection and validation | `KeyScribeKit/Connections.swift:4-8`, `:16-18`, `:172-173`; `KeyScribeKit/UserInputValidation.swift:71-78` |
| Downstream seam | `AppDelegate.swift:78`; `KeyScribeMain/main.swift`; `App/project.yml:25,40`; `App/template.yml:13`; `scripts/catalog-contract/AIServiceCatalog.swift:28-31` |
| Docs and promises | `README.md:53`; `PRIVACY.md:11`, `:21`; `AGENTS.md:16-17` (both STT invariants); `docs/development/ui_design.md:89`, `:1414`, `:1427`, `:1470`, `:3054`; `docs/development/ui_components.md:116`, `:131` |

## Phases

Each phase lands on its own and keeps the app shippable; the flag stays off until the last.

| Phase | Work | Lines (estimate) |
|---|---|---|
| S1 Core | Policy (G1); uploader with both request shapes, one attempt, size cap, status-only errors; `CloudTranscript` with Backup fallback and the release-time check before upload; consent store; `Settings.STT` speech choice and migration; seam and flag; source pins (G3); no-send spy tests (G2) | ~1,000 code, ~650 test |
| S2 Take experience | HUD destination on recording and transcribing; sending and transcribing states; Transcribe on this Mac; upload cap during recording; cancel receipt; History audio record through `DataBoundary` (G4); speech-host preconnect | ~650 code, ~350 test |
| S3 Settings | Speech for dictation card and Cloud section; Add Cloud Model mirroring Add AI Service; Send Test Clip; consent sheet at every entry point; menu entries and caption; AI Services speech lines, Used by, Unused, delete warning; Backup delete block; first-run line; downstream notices | ~850 code, ~250 test |
| S4 Docs | AGENTS.md invariants, README, PRIVACY, FAQ, design, ui_design, ui_components, config_schema; catalog contract (G5) | ~350 |

**Total: about 3,400–4,100 changed lines**, about 1,250 of them tests. The earlier per-mode plan's estimate was
3,000–3,800; the app-wide design drops the per-mode rules but adds consent at every entry point, the Backup card and
two-fact receipts, and the later decisions add the Gemini request shape and the `http` warning.

## Open questions

- Does the proxy a downstream build uses accept audio uploads?
- What wait threshold shows **Transcribe on this Mac** for commands and agent requests?
