# KeyScribe — High-Level Design

> The architecture of the app. Governed by `principles.md`.
>
> User-facing implementation contracts: `ui_design.md` defines the UX, HUD, Settings, menu bar,
> History, and accessibility behavior; `ui_components.md` defines the shared widget vocabulary;
> `icon_design.md` defines the app-icon and menu-bar glyph direction.

---

## 1. Vision

**KeyScribe is a privacy-first, local-first voice dictation app for macOS that is simple by
default and deeply configurable when you want it to be.**

Power comes from composing data-driven modes, pipeline stages, regex, and prompt context.
KeyScribe is not a scripting or plugin platform (YAGNI, `principles.md` §7).

Speech recognition runs **on-device** unless the user picks a cloud speech model. The text that
STT produces then flows through a **staged command pipeline** that is as much of the product
as the recognition itself: dictionaries, replacements, live edits, verbatim spans, and explicit
data-boundary handling. An **optional** BYOK LLM rewrite step can polish the result — and because
that step *can* be cloud, recognizable sensitive patterns get a best-effort tokenization pass before
the request and are restored after when they are found.

### Positioning in one line
> *"Apple Dictation's simplicity, Superwhisper's power, and a privacy story neither cloud
> tool can match — STT local by default, cloud speech and rewrite are explicit choices, and the data boundary is visible
> before dictation content is sent."*

### The wedge
1. **Privacy-first, simple** — STT is on-device by default; the default experience is clean and
   unintimidating. Redaction + restoration reduce optional cloud rewrite payloads without pretending
   they are a security boundary.
2. **Post-processing is the product.** The transform from raw speech to finished text is an
   explicit, staged pipeline — not the opaque single LLM step competitors ship.
3. **Progressive disclosure** — the full power ships, but lives behind Advanced surfaces so
   it never burdens a casual user. *Simple by default, powerful on demand.*

### Hard invariants
- **STT is on-device unless the user picks a cloud speech model.** Cloud transcription is experimental
  and off by default. First run never offers cloud; builds without the uploader show no cloud controls.
- **One app-wide speech choice, never per mode.** An on-device model remains installed as the Backup.
  A refused or failed cloud take transcribes locally. While an on-device engine gets ready, a take may
  go to Apple Speech instead, and the HUD says so.
- **Only explicit, user-configured calls can send dictation content.** The speech uploader sends one
  eligible take's audio to the chosen host after the HUD names it. A confirmed password field at the
  press or release blocks the upload; an unknown field counts as normal. There is no audio redaction
  or dictionary bias payload. Setup tests send a bundled speech clip and generated silence, never user audio. Speech preconnect is content-free
  and credential-free. Separate LLM calls use the connection chosen for that purpose and run after text
  redaction; see `AGENTS.md` for the outbound boundaries.
- **Dictation is batch (commit-on-release) and inserts atomically** — one undo (⌘Z) removes
  the whole dictation.
- **No telemetry, no analytics.** Speech, transcripts, and usage are never collected. The app ships no usage collector;
  `UsageSink` is a content-free seam for a separate build made from this source, nil by default
  (`docs/development/areas/build-and-release.md`).

### Non-goals
- Cross-platform (macOS-only native Swift).
- Required accounts.
- Wake-word / always-listening.
- **Silence-based auto-stop (VAD endpointing).** Evaluated and declined — few valuable use cases,
  only a saved keystroke over the existing tap-to-toggle, the premium category deliberately avoids
  it, and its natural use (long-form) fights our batch/paste model. Revisit only as an accessibility
  feature. (Distinct from the shipped **post-capture no-speech gate**, which runs Silero VAD once on
  the finished take to suppress a dictation that contained no speech — it never stops recording, it
  only decides whether to transcribe what was already recorded.)
- File/batch transcription as a primary surface (diarization capability exists via the STT
  library, but the product is live dictation first).

---

## 2. Principles

This design is governed by `principles.md` (efficiency-as-measured-feature; no hacks /
data-driven; simple architecture; UX-first progressive disclosure; best-of-breed per
feature; consistent visual language; YAGNI; DRY; TDD red→green). Where a design choice below
leans on a principle, it is noted inline.

---

## 3. Target users

- **Primary (default experience):** privacy-conscious Mac users who want dictation that
  "just works" better than Apple's, with nothing in the cloud.
- **Secondary (power surface):** developers, writers, and heavy dictators who want modes,
  custom vocab, regex replacements, redaction, voice-editing of selected text, and optional
  BYOK LLM rewrite.

The same app serves both via progressive disclosure.

---

## 4. System architecture

```
  context: frontmost APP + URL/window title (best effort) ─┐ ranks eligible modes specificity→order
                                                │ (auto-start + which trigger phrases can route)
                                                ▼
  KEY selects its eligible mode (else Direct floor)  ─▶  INITIAL MODE  ──────────┐
                                                                                 │
  mic audio ─▶ [ pre-STT ]  ─▶  SPEECH MODEL      ─▶  raw transcript             │
               (local bias only) (app-wide, batch)                           │
                                                │                                │
                              ┌─────────────────┴───────────────────┐           │
                              │  trigger-PHRASE routing (post-STT)   │           │
                              │  transcript suffix matches a mode's  │  switches  │
                              │  regex  →  adopt THAT mode's         │  remaining │
                              │  post-STT pipeline; strip suffix      │  pipeline ◀┘
                              └─────────────────┬───────────────────┘
                                                ▼
                          [ post-STT stages ]   live edits · replacements
                                                · numbers (ITN) · dictionary recovery
                          [ stateful stages ]   verbatim-mark · clipboard · redaction-tokenize
                                                │  (nonce tokens; local map kept)
                                                ▼
                          DYNAMIC SYSTEM PROMPT assembled from pipeline state:
                          "these dictionary terms are valid, not misspellings …" (hint)
                          "leave tokens like ⟦SN:1⟧ unchanged …" (directive)
                                                │
                        ┌───────────────────────┴───────────────────────┐
                        │            AI REWRITE (optional, BYOK)         │
            [ pre-LLM ] ─▶  cloud/local LLM (OpenAI/Anthropic/Gemini) ─▶ [ post-LLM ]
            context the mode opts into (app) + selection + fragments
                        └───────────────────────┬───────────────────────┘
                                                ▼
                          RESTORE: de-tokenize redaction/verbatim nonces
                                                ▼
                               [ insertion ]  paste (Settings default) · insert/type (TOML escapes)
                                                ▼
                                          target app field
                                                ▼
                          local history (optional) → correction surface that
                          feeds dictionary & replacements
```

### 4.1 STT abstraction (one app-wide speech choice)
**One speech model is current globally.** The user picks it in settings; the whole app uses it. While an
on-device model gets ready after an install or a macOS update, a take may go to Apple Speech instead, and the HUD says so
(`docs/development/areas/stt-engines.md` Preparation and stand-in takes).
The engine is resolved through a **single provider** (one source of truth, DRY) that returns the
global selection — leaving room to make resolution **mode-aware later** without touching call
sites. There is no per-mode STT (YAGNI); the seam stays clean.

**Batch, not streaming.** Most users run LLM post-processing, so live partial text is not needed:
dictation commits on key-release, then runs the pipeline. The result is inserted as **one atomic,
undoable action** (a single ⌘Z removes the entire dictation), which also covers dictation without a rewrite.
Transcribing during capture was built for Apple Speech and retired on 2026-11-11: measured over
107 real-voice clips (`corpus/stt`), its word error rate matched batch (10.5% both ways), and over the 84
clips long enough to stream, release→text fell from 110 ms (batch) to 85 ms — short of the 100 ms gain
set as the bar for keeping a second transcription path. Batch with the press-time prewarm
(`AppleEngine.prepareForDictation`) is the only path.

**Latency budgets (perceived speed).** Batch must still *feel* instant; budgets are explicit and
measured (`principles.md` §1):
- **hotkey → recording feedback:** gated on the microphone actually being live, NOT immediate. The
  mic records from its first buffer (for a modifier-only trigger it starts at the key-down, during the
  chord grace, unless the input is Bluetooth); the start cue BEGINS once the press stands and the mic is live, stays in the recording,
  and the HUD appears at cue END (`ui_design.md` §5's timing contract). So the
  press is acknowledged by silence: ~50 ms on a built-in mic with sounds off, 200–500 ms on a cold
  Bluetooth route. The budget here is READINESS (first delivered buffer), not paint — painting sooner
  would invite speech before anything can be recorded. Measured 2026-11-11 (right Option, built-in mic,
  Fastest), before the mic started at the key-down: grace 157 ms, first buffer 61 ms after the start call,
  cue and pad 102 ms; a word said at the press was lost.
- **release → local text ready:** p50/p95 per engine — a short utterance must feel instant.
- **release → cloud-rewrite ready:** p50/p95 per provider/model (the LLM is the slow leg).
- **max wait → escape hatch:** past a threshold the HUD offers "insert without rewriting," so the
  user is never stuck waiting on the cloud. Waiting longer is the user's choice: a slow model is allowed
  to finish. Nothing ends the wait automatically except these limits. A request that cannot even connect
  to the service within `ProviderTransport.connectTimeout` gives up and falls back to the local text, so an unreachable or dead
  endpoint costs seconds, not a manual skip; the request counts as connected once its body starts going out,
  so a connected model is never cut off by this limit, and a request without a body is left to its session's
  own timeout. Separately, one backstop runs over the whole rewrite, every attempt and retry included
  (`RewriteService.defaultDeadlineSeconds`), which frees a dictation from an endpoint that connects but never
  answers. Per-request response timeouts are at least that long, so they never cut a rewrite off first;
  Settings' connection test keeps its own short response timeout because a person is waiting on it; the
  connect limit applies there too.
  A temporary failure — a dropped connection, a rate limit, or a server error — is retried twice with
  short backoff, or after the server's own `Retry-After` when that is brief; a longer ask, and every other
  error, falls back to the local text at once (`ProviderTransport.retryWait`). The waits between tries
  are short, but each new request can itself run until the rewrite's deadline. These transport retries sit
  inside each attempt of the validation gate's stricter retry (§4.2), so one dictation can send the same
  redacted request several times, all under the one deadline. A request is retried after a lost connection,
  a 408, or a 409 even though the provider may already have finished it, so a provider can bill a rewrite
  twice; this matches the vendor SDKs' policy.

A single `SpeechEngine` interface; concrete engines (the user selects exactly one as active).
A **curated set** of models ships across the **Parakeet**, **Whisper**, **Apple Speech**,
**Qwen3-ASR**, and **Cohere Transcribe** families — `SpeechModelCatalog.all` is the list — all with in-app download/install
except the system-managed Apple engine:
- **FluidAudio / Parakeet Ultra** — **default for English** (`isDefaultEnglish`). A retrained TDT v3:
  same architecture, API and 25 languages, more accurate at the same speed, larger download.
- **FluidAudio / Parakeet TDT v3** — the original multilingual Parakeet (25 languages), a smaller
  download than Ultra; **pyannote speaker diarization bundled** in the same SDK.
- **FluidAudio / Parakeet Unified 0.6B (English)** — the only Parakeet that emits punctuation and
  capitalization. English only, so it is not the default. Reached
  through `UnifiedAsrManager`, not `AsrModels`, so it is a separate adapter under the same kind.
- **FluidAudio / Parakeet TDT-CTC 110M** — compact (~330MB), fast. English only.
- **Whisper** (Large v3 via WhisperKit) — broad multilingual coverage, 99 languages.
- **Whisper Small (English)** — compact English Whisper, smaller and faster than Large v3.
- **Apple Speech** (SpeechAnalyzer, macOS 26+) — zero-install, system-managed. It is hidden on older
  supported macOS releases. One catalog entry, two Apple models: it runs **Apple Speech**
  (`SpeechTranscriber`, Apple's current on-device transcription model) wherever this Mac and language
  support it, and otherwise falls back to **Apple Dictation** (`DictationTranscriber`, Apple's earlier
  dictation model, with broader Mac and language coverage). Each model's locale is mapped through its
  own `supportedLocale(equivalentTo:)` and counts only if that model also lists it in
  `supportedLocales` (the mapping alone accepts languages the model cannot run); when neither covers
  the Mac's language (`Locale.current`), the entry leaves the catalog once the app has checked, shortly
  after launch, so from then on it is not counted usable or made the Backup there. Before the check lands
  it behaves as before: it does not load, and Settings says so. If Apple Speech's download fails, Apple
  Dictation stands in where it covers the language, and the Apple Speech download is retried in the
  background on later dictations, switching over once it succeeds. The choice is resolved once per engine load (`AppleSpeechModelChoice`); Settings
  shows which one is in use and why. Two entries were rejected: no user should pick the older model
  where the newer one runs, and the fallback already covers where it does not. Language coverage is set by macOS and differs by model, so the app states no count.
  `--apple-model dictation` (or `KEYSCRIBE_APPLE_MODEL`) forces the fallback so it stays measurable on
  a Mac that would never reach it. Apple Dictation acts on some spoken words itself (it applies
  keyboard-dictation commands), which Apple Speech does not; no API option disables it.
- **Qwen3-ASR 0.6B** — compact multilingual (52 languages) with native recognition bias.
- **Qwen3-ASR 1.7B** — largest multilingual model (52 languages); the strongest Qwen tier in the
  current benchmark.
- **FluidAudio / Cohere Transcribe 2 Nano** and **Cohere Transcribe 2** — 14 languages, detected per
  take, with no language setting and no recognition bias (the model takes no prompt). Speech in any
  other language comes out as unrelated text, so Settings names the 14 before download. Transcribed
  verbatim, not in the model's cleaned-up mode. The downloads are pinned to a Hugging Face revision
  (`CohereModelProfile`), because the Core ML repos are re-exported in place.

Engines are wired through a single **`EngineRegistry`** descriptor list (catalog ↔ constructor) that
the provider, download path, install reconcile/delete, and the benchmark all derive from — adding an
engine is one descriptor + one catalog entry.

**Engine bias support.** Recognition bias is grounded in the acoustics, never a blind post-STT
find-and-replace (that silently corrupts output). A model biases only if it declares
`supportsRecognitionBias`; those that do take dictionary terms through
`transcribe(wavURL:biasTerms:)` via their own single-pass mechanism:
- **Whisper** — a decode-time conditioning prompt (`promptTokens`); a soft hint the model may ignore.
- **Qwen3-ASR** — native on-device bias (`Qwen3DecodingOptions.context`).

A model whose `supportsRecognitionBias` is false ignores `biasTerms` entirely. Two such mechanisms
were removed deliberately rather than never built: Parakeet's FluidAudio NeMo CTC-WS keyword spotter
and Apple's `AnalysisContext` contextual strings, both because their false substitutions outweighed
their benefit. The Parakeet verdict was re-measured on 2026-10-19 against the then-current FluidAudio,
including its acoustic-rescue-off settings and a verify-only use of its candidate-evidence API, and
did not change: the false substitutions come from the CTC comparison itself on sound-alike phrases.

Independently of the engine, the dictionary still reaches the output two ways: post-STT **dictionary
recovery** (`FuzzyStage`, which runs whenever the mode's dictionary is non-empty) and the LLM "valid
term" hint — so a dictionary entry is never a complete no-op, on any engine.

KeyScribe ships a **small curated list** of the best STT models, not arbitrary model selection.
Custom/other STTs are a later option; the seam stays clean (YAGNI).

**Transcription language follows the active engine.** With one engine active globally, supported
languages are whatever that engine supports (Parakeet 25 / Whisper 99 / Apple 20 / Qwen3 52 / Cohere 14).
A user who needs a language their engine lacks switches engines. There is no STT
language setting and no per-mode language override.

**Rewrite output language follows the content**, which is a separate question from the above and is
not derived from the engine (`SpeechEngine.transcribe` returns a bare `String` — there is no language
label, and one label could not represent code-switching anyway). The rewrite writes in whatever
language `<content>` is already in, per dictation, with **no setting** — see `prompt_design.md`. A
mode that must pin or translate says so in its own `ai_rewrite.prompt`; there is still no `language`
field anywhere.

Model lifecycle: **download → prepare (with progress) → select → delete**.

**Where weights live.** Downloaded STT weights are **consolidated under the KeyScribe support dir**
(`models/<model-id>/`, `config_schema.md`) — KeyScribe points each engine SDK at that path where the
SDK allows a custom download directory, and otherwise manages the SDK's own location through its API
for the same single disk-usage/delete story. In Application Support, not Caches, so the OS cannot
purge them mid-session; they are re-downloadable so deletion is safe and the dir is backup-excluded.
Apple's models are **system-managed** when available (installed through `AssetInventory`, no
KeyScribe-side storage).

### 4.2 Command pipeline (the core)
A linear pipeline of typed stages, each declaring its **position** in the flow. Several stages are
**stateful within a single dictation** (they hold a token→original map).

| Command type | Position(s) | Purpose |
|---|---|---|
| **Dictionary** | pre-STT bias (where supported) + dynamic system-prompt | Bias recognition toward known terms via the active engine's **decode-time** mechanism (§4.1 *Engine bias support* — a per-model capability (`supportsRecognitionBias`); **disableable per engine** in the Speech Models settings); plus post-STT recovery on every engine (see the *Dictionary recovery* row); and always hint to the LLM that those terms are valid/intentional (not misspellings). A hint, not a directive — the LLM may still transform them per the mode. |
| **Replacements** | post-STT | Heard→Replace, literal or regex with substitutions. Both match **case-insensitively** by default (the input is engine-cased STT output; a regex opts back into case with inline `(?-i)`). Rules match the heard text in one left-to-right pass: the longest overlap wins, mode wins equal matches over Global, topmost wins within a scope, and inserted output is never matched again. The result flows into the LLM normally and may be transformed by it (e.g. a "pig latin" mode). Replacements are not protected from rewrite — **except** when one rule consumes the **entire** utterance (modulo trailing whitespace/`.!?`): that "whole-utterance replacement" is inserted **verbatim and bare**, short-circuiting the LLM, redaction, `trailing`, and `trim_trailing_punctuation` (a deterministic spoken command — `slash resume`→`/resume`; see `config_schema.md` *Replacement matching & output*). A literal rule matches only the words it names; the composer offers a one-word rule's `+s` plural as a separate rule the user checks (`ReplacementPlural`), never widening a rule at dictation time. A user regex is screened by **`ReplacementSafety`** before it runs: a nested-quantifier ("evil") pattern that could catastrophically backtrack on the dictation hot path is refused, not executed (there is no way to interrupt a synchronous `NSRegularExpression` match). |
| **Live edits** | post-STT | Spoken commands from a **small documented list** (*insert new line*, *insert new paragraph*, *insert tab character*, *scratch that* (with its common mishearings, `LiveEditsStage.Commands`), *insert clipboard contents*, *begin/end verbatim* — sentence/newline-aware; the insert commands use an explicit carrier phrase, optional "a"/"the", so bare prose is left alone), **opt-in per mode** (one toggle). **"Scratch that" only fires at a clause boundary** — its phrase ends with a terminator (. ! ?) or comma, or ends the utterance — so literal use ("scratch that lottery ticket", a continuing word follows) is left as text. Matching tolerates a trailing terminator/comma; the gate is scratch-only (newline/tab fire inline). **What it removes:** the words just said — the current segment (since the last terminator or newline command); when the same sentence goes on after the command (it does not end with `.`, `!` or `?`; up to the next spoken command) and that correction starts with at least two of the scratched words in a row, only from there (`…to the store to buy milk, scratch that, to the mall` → `…to the mall`; the longest run, the earliest on a tie). Anything less, a single shared word or a shared ending, cannot place the boundary, so it is a restart and removes the whole segment (`I have twenty five things, scratch that, six things` → `six things`); or, when that segment is empty (a punctuating engine ended the clause with its own terminator, e.g. `…here. scratch that.`), the **one previous clause** (back to the nearest terminator/comma/semicolon/colon), stopping at a newline/paragraph break so it never crosses a structural boundary. Scoping the fallback to a clause rather than a whole sentence bounds a mis-fire — under-deleting is re-issuable, over-deleting is silent. This leans on the STT punctuating a spoken correction, so a non-punctuating engine (e.g. Apple) **under-fires rather than corrupts**. **Pause-punctuation absorption:** a command is an invisible operator, so the whitespace/comma the STT hangs on its boundary — **or between the operator's own words** when the speaker pauses mid-command (`insert, new line` → `⏎`) — is absorbed with it and re-normalized to one space (`blah, insert new line, foo` → `blah⏎foo`). Commas + whitespace only, at the boundary and interior alike — a sentence period is kept whether it precedes the command (`done. insert new paragraph next` → `done.⏎⏎next`) or falls inside it (`insert new. Paragraph two` is left as text, not eaten), and verbatim content keeps its own edge terminators/`;`/`:` (`begin verbatim foo(); end verbatim` → `foo();`). Pause-agnostic: no pause → nothing to absorb → same output. |
| **Numbers (inverse text normalization)** | post-STT | Optional per-mode deterministic spoken-number → digits ("twenty five" → "25"), `commands.numbers`. Conservative by design: a run that does not form one unambiguous cardinal is left exactly as spoken (preserves year idioms like "twenty twenty six"). Wrong number output is worse than none. **Tier 1 decorators** fold in the low-ambiguity cases around a validated cardinal: sign ("minus five" → "-5", only when not preceded by a number, so subtraction is left alone), decimals ("three point one four" → "3.14"; fractional part is single digits only), percent ("fifty percent" → "50%"), and ordinals ("twenty first" → "21st"). Each decorator only fires on a cardinal that already parses and clears the standalone-small gate; anything ambiguous echoes the spoken words. **Tier 2** (currency symbols + placement, thousands grouping, dates, times) is locale/house-style/context-dependent, so it is left to the optional LLM rewrite (and skipped entirely in no-LLM modes) rather than guessed deterministically here. |
| **Dictionary recovery** | post-STT | Snaps mangled words to dictionary terms ("charge bee" → "ChargeBee") via the `FuzzyStage` (Levenshtein gated by a consonant-skeleton phonetic key; the dictionary stays a *hint*, not a protected substitution). A near match needs the key to see every letter of both words once accents are dropped and letters with no accent-free form are spelled out (ß as "ss", æ as "ae"), so a word in a script the key does not cover (Cyrillic, Greek, CJK) only ever gets the casing and spacing fix, never a near match. A short word or short term (under the minimum in `FuzzyCorrector`) gets only the casing, spacing and accent fix, because a short name sits one vowel from an everyday word ("make" → Mike). A near match never changes a number: the key ignores digits, so both words must carry the same digits ("llama2" never becomes Llama3). Nothing beyond the edit cap recovers, and split words ("Yuga Bite") are never joined by a near match. A plural is matched exactly only: the heard word or split pair minus a trailing "s" (or "es" after a sibilant) must equal a term of at least the near-match minimum, and the heard suffix is kept ("meta fields" → Metafields), so a plural changes casing and spacing, never letters. **Runs unconditionally whenever the mode's merged dictionary is non-empty** — no toggle: adding a term is the opt-in, removing it the remedy, per-mode dictionaries scope it (matching Replacements). This reaches **every** engine's output, not only the bias-capable ones. The one mechanism control that remains is the per-engine recognition-bias **disable** (`recognition_bias_disabled_engines`); the former per-engine recovery keys (`dictionary_recovery_enabled_engines` / `dictionary_recovery_disabled_engines`) are obsolete — ignored on read, dropped on write. |
| **Verbatim** | tokenize **before** the text stages / restore last | A **live edit** (enabled by the live-edits toggle): spans delimited by spoken triggers ("begin verbatim" / "end verbatim") are pulled into a **single nonce token** **before** live edits / replacements / numbers / fuzzy run, so the span is protected from **everything except STT** (the text stages and the LLM all see only the token); restored verbatim after. Same machinery as redaction, different intent and position (protect-from-edit, first vs withhold-sensitive, last). **Spans are flat** (no nesting): the first "begin verbatim" pairs with the first close marker; a second begin before that close is protected as content, and a lone "end verbatim" with no open begin is ordinary prose. **Close matching is exact-first, then a phonetic "end"-like rescue:** an exact "end verbatim" always wins; only if a span has no exact end does a fallback pass accept a close where the word before "verbatim" is phonetically "end" (`FuzzyCorrector.phoneticKey` prefix + `levenshtein`, so the STT "and"↔"end" and "en"↔"end" mishears close the span while "send/bend/lend verbatim" do not) — the rescue can never override a correctly-closed span. **An unclosed span fails closed**: it protects to the end of the utterance (so content the user meant to shield never reaches the LLM) **and keeps the literal "begin verbatim" marker as the visible tell** — tokenized *with* the content, so it survives an LLM rewrite (the gate only guarantees nonce tokens, not surrounding prose) — making a missed close legible in the inserted text rather than a silent raw tail; one ⌘Z still removes the whole dictation. |
| **Insert clipboard contents** | tokenize **before** the text stages / restore last | A **live edit** (same toggle): the spoken phrase "insert clipboard contents" is replaced by a **single nonce token** (its own `CLIP` type, so it can never collide with a `VERB` token when both appear in one dictation) wrapping the host-captured clipboard string — same machinery and position as Verbatim, but the token's value is external (the clipboard) rather than a delimited span. So pasted clipboard text is inserted **as-is** (character-for-character, opaque to replacements/numbers/fuzzy) and **never crosses the cloud boundary** (the LLM sees only the token) even in an AI-rewrite mode. The clipboard is read **only when the command will actually fire** (a `mentions` check, run after verbatim tokenization, gates the read — so an ordinary dictation, or a phrase deliberately wrapped in a verbatim span, never touches the clipboard), before any ⌘C/⌘V staging, as **text** (plain-text flavor, or the plain rendering of rich text via an `NSAttributedString` fallback — formatting is dropped since insertion is plain text). A **non-text clipboard** (image, copied files) or an empty clipboard yields no text, which leaves the phrase as literal words, except in the Agent mode (`AgentClipboard`): there copied files become their paths, and an image or PDF is saved to a temporary file and becomes its path, never fenced, so the agent can open it; a connector that takes images also attaches the image itself. Sorts **after** Verbatim, so a clipboard phrase inside a verbatim span stays literal. Dictation only — not edit-in-place, where the selection-capture ⌘C has already overwritten the clipboard. A pathological clipboard containing the fence sentinel (`⟦SN:…⟧`) cannot hang restore — the fixpoint is pass-capped (`Tokenizer.restore`). **"Insert clipboard as code"** (`ClipboardTokenizer.codePhrases`) wraps the same value in a Markdown fence longer than any backtick run in it, and puts the line breaks that set the block apart inside the token, so no text stage or rewrite can move them; it swallows the terminator the speech model put after the phrase. |
| **Privacy / redaction** | tokenize **after** the text stages / restore (+ system-prompt) | **Best-effort pattern matching** of sensitive data (API keys, PII, credit cards, …); matched spans are tokenized out of the fully-transformed text **before** the (possibly cloud) LLM and restored after. Enabled per-mode via a **privacy** toggle. Privacy mode also **forces context off** (§4.4), so the redacted transcript is the only user content that can leave the machine. |

**Stateful tokenization & restoration (verbatim / redaction).** Verbatim and redaction share one
mechanism: a span is replaced with a **nonce token carrying a type and an incrementing index** —
same value → same token within the dictation, distinct values → distinct indices (e.g.
`⟦SN:REDACT:1⟧`, `⟦SN:VERB:1⟧`, a distinctive sentinel chosen to resist LLM mangling). Verbatim is
delimited by spoken triggers ("begin verbatim" / "end verbatim") and pulls the whole chunk into a
single token. The token→original **map lives only in memory for that dictation, is never written to
history or logs**, and is applied in **reverse (LIFO)** after the LLM returns.

**Redaction is best-effort and is presented as such.** Pattern matching will miss things; the UX
never implies a guarantee. The privacy toggle and related copy say "best-effort," so KeyScribe never
creates a false sense of safety.

**Dynamic system-prompt injection.** The LLM system prompt is **assembled from pipeline state**,
not static. As stages run they contribute constraints:
- Dictionary terms present in the transcript → a hint: *"these terms are valid and intentional, not
  misspellings: …"* (the LLM may still transform them per the mode).
- Redaction/verbatim tokens present → a directive: *"leave tokens like ⟦SN:1⟧ unchanged."*
This is the mechanism that keeps tokenization and vocabulary intact through rewrite.

**Post-LLM validation gate (hard).** Token survival is enforced at runtime, not only tested. Before
restore, a deterministic gate checks the LLM output: every token that was actually sent to the model
returns **exactly once** (unless the mode explicitly allows deletion), no **stray sentinel-like
tokens** are present — including an issued token that was not in the sent payload — and the output is
**non-empty**. On failure the rewrite is **retried once** with a stricter minimal prompt; if it still
fails, KeyScribe **falls back to the local (un-rewritten) text** with a HUD notice and never inserts
partially-restored text. A service with no rewrite model, or one the build does not offer, is never asked
(`RewriteService.refusal`): nothing is assembled or sent, and the take takes that same local fallback. A dropped redaction token would leak the protected span; a dropped verbatim
token would corrupt the insert — so this gate is a **safety requirement**, not output normalization.
Opted-in context (visible/selected text) is treated as **untrusted data, not instructions** — kept in
separate delimited blocks (`prompt_design.md`); the
gate is the cheap guardrail against context steering the rewrite or dropping tokens (indirect prompt
injection). There is no prompt-injection classifier — the deterministic checks are the guardrail that
fits the product.

#### 4.2.1 Command pattern & ordering
Each stage is a **Command object with a forward `apply` and an inverse `post`** (the token→original
maps live in the tokenizing commands). A command declares its **position** in the flow and an
**order index** within that position; the host runs every `apply` forward (position/order), then the
optional LLM + validation gate on the text, then every `post` in **strict reverse** — so a command
that tokenizes in `apply` and restores in `post` unwinds LIFO *by construction*, not by where a
restore call happens to sit. One-way text stages leave `post` at its default no-op. **Ordering is a
first-class concern — getting it wrong silently corrupts output or leaks a span**, so the canonical
order is fixed and explicit:

```
1. pre-STT        dictionary bias / system-prompt vocab seeding
2. STT            (single global engine, batch)
3. verbatim mark  verbatim tokenize · then clipboard tokenize   (apply) — BEFORE the text stages, so
                                            a verbatim span / pasted clipboard is opaque to them and
                                            to the LLM (protected from all but STT); clipboard sorts
                                            after verbatim so a clipboard phrase inside a verbatim
                                            span stays literal
4. post-STT text  live edits → replacements → numbers (ITN) → dictionary recovery   (apply)
                  (StageOrder: liveEdits 0 · replacements 10 · numbers 20 · fuzzy 30;
                   dictionary recovery is the FuzzyStage, and runs whenever the mode's merged
                   dictionary is non-empty — on every engine, bias-capable or not)
5. redaction mark redaction tokenize       (apply) — AFTER the text stages, on the fully-transformed
                                            text, just before the LLM (produces nonce tokens + prompt
                                            constraints); only when privacy is on AND a rewrite runs
6. assemble       dynamic system prompt + user prompt (context blocks)
7. pre-LLM        final payload assembly
8. LLM            optional BYOK rewrite
9. post-LLM       output normalization
10. validate      HARD gate: every token present in the model payload returns exactly once; no stray
                  ⟦SN:…⟧ tokens, including issued-but-unsent tokens; non-empty. Fail → one stricter
                  retry → else local fallback + HUD.
11. restore       run every command's `post` in STRICT REVERSE of apply — redaction restored first,
                  verbatim last (LIFO). Runs on EVERY path (rewrite, fallback, and no-LLM).
12. insertion     paste (primary) / insert / type — atomic, one ⌘Z
```

Every stage list (a take, a selection, a voice-command reading, the history preview, the commands check)
is assembled by `TakeStages`, and `SourceInvariantsTests` pins that, so the lists differ only in the inputs
their callers pass, never in how they are built. The one exception is `ReplacementPreview`, which compares
two rule sets with a bare `ReplacementsStage` each rather than running a pipeline.

Ordering rules that matter (the footguns):
- **Verbatim tokenizes FIRST (before the text stages)** — a verbatim span must be protected from
  live edits / replacements / numbers / fuzzy *and* the LLM, i.e. everything except STT. Because it
  is an opaque token before any cloud call, a secret inside a verbatim block is also shielded for free.
- **Replacements before redaction tokenization** — so redaction sees the corrected text and a
  replacement can't rewrite a redaction nonce token.
- **A whole-utterance replacement short-circuits the rest of the pipeline** — when one replacement
  rule owns the entire utterance (modulo trailing whitespace/`.!?`), the replacements stage reports
  a bare value on the `PipelineContext`; the host inserts it verbatim and skips the LLM, redaction,
  `trailing`, and `trim`. Detected **at the replacements stage** (not as a pre-pass) so it honors
  live-edits-before-replacements and freezes the rule's own text before numbers/fuzzy can mutate it.
  The value is the winning rule's generated output, except that the words a regex rule **captured**
  (`$1`) are still dictation: `Pipeline.forward` runs the later text stages (numbers, fuzzy) on each
  capture, keeping the whitespace that joins it to the rule's text. A capture split that does not
  reproduce the regex engine's output leaves the whole value frozen. Bypassing the LLM makes redaction moot — nothing leaves the
  machine.
- **Redaction tokenizes LAST of the post-STT steps** — nothing after it (until restore) should mutate
  its tokens; it captures secrets in the final outbound text.
- **Restore is `post` in strict REVERSE of `apply` (LIFO)** — nested/overlapping spans unwind
  correctly, and it runs on every path including no-LLM (so verbatim markers are always stripped and
  the span restored even with no rewrite).
- Within a position, order is **explicit (index), never incidental** (DRY).

### 4.3 Modes & routing
A Mode is a **named bag of config** the generic pipeline executes. The pipeline never branches on a
mode's name or purpose (`principles.md` §2). Routing happens in two phases because some triggers are
known before speech and some only after:

**There is no separate "global hotkey."** A hotkey always belongs to a mode; the familiar Fn/Globe
key is simply the trigger key of whatever mode owns it — by default the **Direct** floor (§4.3).
What users informally call "the global hotkey" is just that Fn binding.

**Phase A — known before STT (full pipeline available):**
- **Trigger key(s):** press styles are **hold-or-tap** (push-to-talk while held *or* fires on a quick
  tap), **hold-only**, **tap-to-toggle**, and the TOML-only **start** and **stop** actions. A starting
  key **selects its mode** as the initial mode and runs
  that mode's *entire* pipeline including pre-STT bias. A key only selects a mode that is **eligible in
  the current context** (its constraints match): pressing a key bound to a Slack-only mode while in
  Slack runs it; pressing it elsewhere does **not** — an app constraint scopes the mode for *every*
  start trigger, not just automatic selection. Stop-only entries do not participate in start-key
  resolution or its candidate trace. When **several modes share the starting key**, the eligible bound mode
  wins: a mode no spoken phrase can reach first, then the most specific, then declaration order (see the
  specificity rule below), with an unconstrained bound mode as the fallback — so one key can drive a
  Slack-only mode without a spoken phrase in Slack and a plain mode everywhere else. **A press never
  silently borrows a different configured mode:** when no bound mode is eligible
  here, the key falls through to the **Direct** floor (see below) — dictation without a rewrite —
  **but only when Direct owns that key**. That precondition is what the documented same-key recipe
  supplies, and it is what makes the fall-through read as "the key started plain dictation" rather than
  as one mode's shortcut quietly running another mode. With Direct bound elsewhere the user never gave
  this key to Direct, so the press does not dictate at all. (The STT *engine* is global — modes do not
  pick it; see §4.1.) A trigger is a held **modifier-only set**, a **modifier+key chord**, a bare
  **function-row key**, or a **mouse button** other than left/right; every other key needs at least one
  modifier, so a trigger can never swallow ordinary typing (grammar: `config_schema.md` "Key
  descriptor format"). The **recommended default is Fn/Globe with hold-or-tap**, bound to Direct,
  with **right-Option** as a conflict-free alternative. Holding **Hyper** (⌃⌥⇧⌘) can be a trigger.
  Conflicts with system/other-app shortcuts are handled **best-effort** (detect and warn at
  assignment).
- **Context constraints (`bundle_id` / `bundle_prefix` / `url_pattern` / `window_title`):** the
  frontmost app, and the URL / window title when detectable, are identified **best-effort** to **gate
  and rank the eligible modes** in that context. A constraint ANDs all of its fields. A constraint
  **gates** the mode (it cannot run outside its context, by key *or* voice) and, among eligible modes,
  **ranks** them. The eligible set bounds both the key press and Phase-B voice routing. The one
  deliberate escape hatch is the menu: picking a mode by name runs it regardless of context. (`url_pattern`
  needs an Automation prompt and `window_title` an extra AX read, so each is probed only when some
  enabled mode actually uses it.)

**Mode resolution (one resolver, both phases).** When no key is pressed, Phase A picks the initial
mode; when a transcript suffix matches, Phase B picks the routed-to mode. Both use the **same rule
over the eligible (context-allowed) modes: specificity first, then declaration order.** A constraint
scores by summing the narrowness of each present field — **`url_pattern`=4 > `window_title`=3 >
`bundle_id`=2 > `bundle_prefix`=1** — so fields combine (`bundle_id`+`url_pattern`=6 beats
`url_pattern` alone=4) and a mode constrained to the *current* context outranks a less-constrained
one; an **unconstrained** mode is the least specific (0). Equal specificity breaks by the mode list's
declaration order, with one rule ahead of both for the **pressed key**: a mode that no spoken phrase can
reach beats every mode a phrase can, whatever their specificity. Specificity and then declaration order
decide among the modes without a phrase, and among the phrase modes only when no mode without one is
eligible. A mode with a phrase on a shared key is the variant the phrase asks for, so the key alone starts
the other mode and saying the phrase switches to the variant in Phase B. Letting a narrower app rule win
the key instead made the phrase pointless and the other mode unreachable in that app, and the Agent mode,
which cannot be scoped, lost its key to any scoped variant. A phrase counts only if it can route (not
blank, a valid and safe pattern, not an Agent mode's) and needs words to match: one that matches with no
words said (`$^`, a wholly optional `(as draft)?`) gives no reason to yield the key, and Settings refuses
it. Two modes on the same start key, written the same way, where exactly one has a phrase that counts
are not reported as a shortcut collision. Only **constrained**
modes auto-start in Phase A; if none match, resolution falls to the
**Direct** floor. There is **no separate "default mode"** — Direct *is* the single catch-all
(it owns Fn out of the box) and what every unmatched trigger lands on. Unconstrained modes never
auto-start — they are reachable by **key or voice only**. When a key is pressed but **no mode bound
to it is eligible here**, the press falls to Direct **if Direct owns that key** — it still dictates,
just plainly. If it does not, the press does nothing: silently when that is known before the mic opens,
otherwise as a cancel.

**Constraints also gate whether a key is CLAIMED, not just which mode runs.** A trigger belonging only
to modes whose `bundle_id` / `bundle_prefix` rule out the frontmost app is left unregistered there, and
registration is rebuilt on app switch. This matters because claiming is not free: a chord registered
through Carbon is **suppressed from the focused app**, and a bound mouse button is swallowed outright,
so a scoped mode used to break its key in every *other* app. Only the bundle fields can do this —
`url_pattern` and `window_title` are unknowable without probing (an Automation prompt per navigation,
an AX read per title), so a mode scoped only on those keeps its key claimed everywhere and the decision
stays at press time for starts. Stop acts on the current recording without resolving a mode or probing
its owning mode's URL/window constraints.

**Separate start/stop actions.** A `start` press while busy is ignored, including during a rewrite.
A `stop` press commits whichever dictation is recording, cancels a take still waiting for microphone
startup, and does nothing after recording has ended. Releasing either key does nothing. App switches
and configuration changes defer registration rebuilds until idle, preserving the stop bindings that
were registered when the take started. Switching apps therefore does not strand the recording or
retarget its mode; the existing insertion guard copies the result if another app is focused at delivery.
Registered stop chords and mouse buttons remain reserved even while idle.

The same predicate narrows **whether a press waits for a probe at all**. The deferral gate asks
`requiresURLContext` / `requiresWindowTitleContext` over the modes the frontmost bundle cannot already
rule out, not over every mode — otherwise one URL-scoped mode anywhere in the config forces every press
onto the deferred path, and a "no mode can serve this" verdict that would have been silent arrives after
the mic is open. So a constraint carrying **both** `bundle_id` and `url_pattern` (they AND) resolves
inline outside that browser and the press is a silent no-op, while inside it the URL is still probed.
A `url_pattern` alone keeps the audible cancel; that is the cost of routing on something only knowable
once dictation has started.

**A mode whose output is a command.** The **Voice Commands** system mode
(`_voice_commands`) sets `output = "voice_command"`. That is data, not a
mode identity: the pipeline branches on the output kind. Such a take skips Phase B entirely (a spoken
suffix never re-routes a command into a dictation mode), and skips the rewrite and insertion; History
records it as a command (Result is what it ran, plus why it failed) under the usual History rules —
the heard transcript, after the mode's replacements and dictionary clean it (Global vocabulary included,
like every other mode, unless its file sets `include_global = false`), is parsed as a closed set of command
words, and a saved command is reached only after its verb: a place, link, or tab search after a focus verb, a
script or shortcut after `run`. A saved name said alone acts on nothing and answers with the phrase to say.
A saved name matches in whole words right after the verb; the longest wins, and only then are the words after it checked against what that command
accepts, so a failed check explains instead of falling back to a shorter name. **Run** resolves only against
the user's configured scripts and shortcuts; focus verbs resolve only against apps, the user's places, open windows, and open browser tabs (window
titles are read over Accessibility on this Mac and tab titles over Apple Events, each only when nothing
before it matched), with a near-miss snapped against all of them and, last, an app's name heard as two words
("find her" → Finder) joined back, and **go back**
returns to the previous window or app (`config_schema.md` "`voice_commands.toml`"). File order never decides
between `note` and `note work`; equally long names ask. Saved commands are one ordered list, each with a
stable `id` that renames and edits keep, so anything that refers to a command (a pending choice today)
refers to the id, never the name. Every saved phrase matches the same way whatever the command does:
normalized whole words, with alternatives only as explicit `say` entries; loose matching is reserved for
navigation targets reached through a verb. Execution, **Preview a command**, and each command sheet's
preview all go through one `VoiceCommandResolver.route` on the transcript after the mode's replacements,
so a preview cannot disagree with what runs. If per-app scope is added, it breaks an equal-length tie in
favor of the command scoped to the frontmost app before anything asks; it never outranks a longer name.
It never inserts, pastes, copies, submits, or touches the clipboard. Resolution is local and has no
rewrite request. Transcription follows the app-wide speech choice (§4.1); opening a saved web place
loads that site in the browser. It opens only apps and URLs the system or the user's file
names, never a URL built from speech. **Spoken text reaches only an action's input the user marked with
`{text}`**: for a script, the argv elements of a program started directly (`Process`, no shell) that contain
the placeholder, so speech keeps those argument boundaries, never becomes extra arguments, and is never
evaluated by KeyScribe, though the program itself can still interpret it as code; for a macOS shortcut, the standard input of
`/usr/bin/shortcuts run`, with the shortcut named by identifier as one argv element. The script or shortcut
is the user's own. As an added guardrail, validation refuses a script whose program has a
known interpreter file name (a shell, `env`, `osascript`, …), as written or after following symbolic links, or a
known wrapper launching one, when any argument carries `{text}`, so the direct `sh -c {text}` setup
cannot be saved and does not run. The refusal is checked when the action is saved and again at launch, never at
load, so it disables only that action; that is accident prevention by name, not proof that an accepted script is
safe. Either runs as the user; what it does with the text, including sending it to online
services, is outside KeyScribe's invariants, which is why `PRIVACY.md` says so. An action still running
after the short report window is shown as started and never killed; its later result updates the History
entry it wrote.
A script is never matched by a near-miss, and its name is never fuzzy-corrected by the dictionary. Dictionary
correction applies only to an app or place target after a verb and to the words after a saved command's name, and a
correction that would change which saved command matches is dropped, so a guess cannot turn an app-switching
command into script execution, run a different script, or snap to a saved name. It is never the Direct fallback and is
reachable only by its own shortcut.
**What a verb may start is part of the parse, not a check before acting.** An opening verb may start an
app or load a saved link; a switching verb reaches only what is already running (`VoiceCommandReach`). The
reach travels with the command through matching (a closed app answers only to an exact name, with an
explanation instead of an action, and never enters the looser tiers where it could take a phrase from
something open), through a pending choice (`VoiceCommandChoice.reach`), through the sidebar and tab reads
(only an opening command starts an app in order to read it), and into execution, which raises a switching
target by its process rather than through a call that can launch it, since a running check followed by a
launch-capable call would race. Browser scripts address the browser's process as well
(`BrowserScripting.run(_:pid:)`), because AppleScript starts any app a script names: a browser that quit makes
the script fail instead of restarting. A saved name said on its own acts on nothing, and **go back** never
starts an app.
**Ambiguity asks; it never guesses.** Ties at the winning match step resolve to a typed
`VoiceCommandChoice` (frozen candidate identities and order, the spoken target, any `{text}` input, and
the full match count) rather than to a recency or intent tie-break, because a wrong switch can expose a
window that "go back" cannot un-show. `VoiceCommandRunner` keeps the one live choice in memory beside
`backTarget` — never persisted — with the original origin, and owns its validity and idle expiry on an
injected monotonic clock. The Voice Commands trigger claims it when the mode resolves, before recording,
so expiry is suspended for the whole answer; any other mode starting dismisses it. An answer is parsed by
the pure `VoiceCommandChoiceAnswer` (an explicit table of digits, cardinals, ordinals, and STT homophones,
whole-utterance only) after the mode's replacements; a number is never action input. A selection
consumes the choice before any `await`, so a click and a voice answer cannot both run, and it resolves
**only the chosen candidate** against the current configuration — re-reading browser tabs for a place,
and reporting a removed or repointed entry as unavailable instead of re-searching by name. A row click,
Cancel, a voice answer, and every timer carry the choice's id, so a stale one cannot affect a newer list.
Numbers mean nothing outside a live choice.

**Phase B — known only after STT (trigger-phrase routing):**
- **Trigger phrase(s):** a mode may have **multiple** spoken phrases (e.g. *"as pig latin"*
  or *"pig latinize"* both route to the same mode). Because they depend on STT output they **cannot
  run pre-STT**. A phrase is matched at the **end** of the transcript — case-insensitively, on a word
  boundary, and after trailing punctuation/whitespace that STT appends is trimmed — so a bare phrase
  routes without any regex syntax; each phrase is also a regex for power users (`(?-i)` opts back into
  case-sensitivity). If the transcript suffix matches an eligible mode's phrase, KeyScribe **adopts
  that mode's remaining post-STT pipeline** and strips the matched suffix (raw-suffix routing). When
  several eligible modes match the same suffix, the **specificity → declaration-order** rule above
  picks the winner.
- **Routing adopts only the *post-STT* pipeline.** The base mode's pre-STT stages already ran and are
  not redone; the routed-to mode's pre-STT stage (dictionary **recognition bias**, the only pre-STT
  stage) **never applies on a voice route** — recognition bias is fixed at STT time from the Phase-A
  mode, before the suffix that triggers a Phase-B route is even transcribed. So a voice-routed mode
  forgoes only its *own* dictionary's recognition-bias contribution; its dictionary still feeds the
  post-STT LLM "valid term" hint. An edge case worth knowing, not a correctness concern.

Each mode also carries:
- **Dictionary & replacements** of its own, and may optionally **exclude the global**
  dictionary/replacements.
- **Privacy toggle** — when on, best-effort redaction (§4.2) runs for this mode, and **context is
  disabled and prevented** for the mode (§4.4): the context checkboxes are forced off and locked, so
  no app/selection text can be sent to the cloud alongside the transcript. Redaction therefore
  only has to cover the transcript.
- **Live-edits opt-in** — whether the spoken command list (insert new line, insert new paragraph,
  insert tab character, scratch that, insert clipboard contents, begin/end verbatim) is active for
  this mode.
- **Context opt-in** — checkboxes for what to send to the LLM: **App** and **preceding text**
  (bounded text before the caret, native-only/best-effort) (§4.4). (The URL is a routing key only,
  never sent — §4.3.)
- **Shared prompt fragments** — named, reusable snippets **appended** to the mode's prompt (e.g. a
  "my voice" fragment shared across email and Slack modes). Appended in order, kept simple.
- Optional **AI rewrite** (a **named LLM connection** + prompt + fragments + opted-in context).
- **Insertion method**; **exclude-from-history**.

**The Direct floor (there is no separate "default mode").** The **Direct** floor (id `_direct`,
**shown to users as "Plain Dictation"** — "Direct" is the internal name) is the single always-available
floor: it **owns Fn/Globe out of the box** and is what every unmatched trigger — a key whose bound
modes aren't eligible here, or a no-key/no-context start — lands on. There is deliberately **no second
"default mode" designation**: a configurable everyday default plus a locked floor was two competing
catch-alls (and a constrained default could itself fail to match and drop to the floor — confusing),
so they are merged into Direct. The everyday mode is simply *whatever you bind to Fn* — Direct by
default; bind a different mode there to change it.

Direct is a **guaranteed minimal recipe** that can never be deleted, duplicated, or made-default: **never an LLM rewrite, never context, never edit-in-place, no vocabulary
of its own** (it relies on the **global** dictionary and replacements). The app-wide speech choice
still applies.
A few fields *are* user-editable — its **trigger keys**, insertion method, trailing/submit, live-edits, trailing-punctuation trimming,
and whether it **records to history** (it records per the global History setting by default; you can
switch that off for Direct specifically). It occupies a reserved **system-mode id namespace** (a
leading underscore, `_direct`) that the mode-name slugger can never produce, so a user-created mode can
never collide with it (only the built-in ids are system modes; a hand-made `_`-prefixed file is an ordinary
mode); locked fields are re-enforced on load so a hand-edit can't weaken the floor. The
recording HUD shows **Plain Dictation** while it runs, so a fallthrough is honest, not silent. This
makes a key press a two-part promise: a constrained mode scopes only its *processing*, never your
*ability to dictate* — when the recipe does not apply here, the floor still types your words.

**Shared-key limitation.** When two modes own the same physical key (e.g. Plain Dictation and an
app-scoped mode both on Fn — the intended "context disambiguates" workflow), the resolver still picks
the right starting mode by context (and, on a shared key, a mode without a spoken phrase before any with one),
but the *gesture* (including the start-only or stop-only action) is
shared: one physical key has one interpretation, taken from the higher-precedence mode (Plain Dictation
leads, since system/declaration order). A shared key can't have two press styles at once — this is
inherent, not a routing bug. A key that starts one mode and stops another is reported as a conflict
where their registration scopes overlap, even when context would otherwise separate their mode
selection. The warning does not change registration precedence; use different keys for opposing actions.

**Edit-in-place is a capability, not a magic mode.** There is no special "edit selection" mode — any
mode can be configured this way. The flow:
1. user **selects text** in the target app,
2. presses the **mode-specific key**,
3. **dictates transformation instructions**,
4. the mode combines its **prompt + the transcribed instructions + the selected text** and the LLM
   produces the result, which **overwrites the selection**.

This requires a reliable **"copy selected text" capability**. Synthesized **⌘C → read pasteboard is
the universal method** (works in Electron/Chromium/native); AX `kAXSelectedText` is a **native-only**
enhancement (empty on Electron/Chromium), so ⌘C-copy is the primary path and AX a bonus where
present. It is the one case that bends the Mode model (input is selection+voice, output overwrites),
but it stays a configured mode, not an engine fork. The selection is read after the take is
transcribed, once the trigger key is released, so the copy keystroke never fires while the user is
still holding the trigger's modifiers.

**Answering about the selection is the same capability with a different output** (`output = "speak"`). The flow is identical up to the LLM call, which uses an
answering system prompt (`prompt_design.md`) and an answer-sized output budget (the connection's own
`max_tokens`, not one sized to the selection). The reply goes through the same validation gate with two
relaxations an answer needs: a protected token may be left out or repeated, but an invented or altered
token still fails. Restored values are shown and read aloud locally. Nothing is inserted and the
selection is untouched; a failed or cut-off answer is reported and nothing is spoken. App identity and
preceding text are never sent with an answer. The answer text appears in the speaking panel at once,
and the natural voice reads it a sentence at a time, so the first sentence plays while the rest are
prepared (`NaturalSpeech`, `SpokenAnswerOutput`). The voice reads `SpokenResult.spokenForm` of the answer
(no Markdown, code marks, or links) while the panel shows it as written. An answer interrupts an agent
reply or notice that is playing; an interrupted notice is read again once the answer ends, and an
interrupted reply is left for "repeat that"; a new recording or Escape stops
the answer. Ask About Selection is offered as a template and is not seeded automatically.

### 4.4 AI rewrite context
A mode **opts into** the context it sends to the LLM via checkboxes — **App** and **preceding text**
(a bounded amount of text immediately before the caret, native-only and best-effort) — plus the
current selection when it is an edit-in-place mode. Nothing is sent that the mode did not opt into.
Optional, BYOK, and only over redacted payloads.

**The URL is never sent to the LLM.** It is a *local* routing key only (`url_pattern`, §4.3): matched
against a regex on-device to rank modes, never transmitted. As rewrite context it adds little over
the app identity while disproportionately widening the cloud payload — URLs routinely embed session
tokens, record ids, and search queries the user never sees. So URL is scoped to routing; app identity
and preceding text are the only situational context channels.

The frontmost **app/bundle id is always available**. (Browser **URL detection** — AppleScript/Apple
Events per browser, not AX — feeds `url_pattern` only, §4.3/§4.5.)

**Privacy mode forces context off.** When a mode's privacy toggle is on (§4.3), the context
checkboxes are **disabled and locked off** — visible/app/selection text is never attached. This is
the deliberate resolution to the payload-leak problem: rather than run redaction over large untrusted
context blocks (and miss things, best-effort), privacy mode simply **prevents context from leaving at
all**, so the transcript after best-effort recognizable-span redaction is the only user content in
the rewrite payload. Context-aware rewrite and privacy are therefore mutually exclusive per mode
by design. This does not alter cloud speech.

- Opted-in context chunks are appended as **fixed, clearly-delimited blocks** in a stable order,
  alongside the mode's prompt and shared fragments. Prompt + system-prompt structure is designed in
  `prompt_design.md`. (User-defined prompt templating that places chunks at arbitrary points is a
  confusing footgun — out of scope, YAGNI.)
- **LLM floor: Gemini Flash Lite.** The lowest-common-denominator target. Prompt structure is tuned
  to be reliable on a fast/cheap model — explicit, well-delimited, concise — not dependent on
  top-tier instruction-following.

### 4.5 Insertion
**Paste is the primary method and the Settings behavior.** Paste lands text across
Electron/Chromium/native and **undoes in a single ⌘Z**. **AX-insert and type are unreliable** (no
visible insert in several apps; some apps also intercept the keystrokes), so they remain TOML-only
compatibility escapes for the few targets that benefit (Settings treatment in `config_schema.md`).
AX-insert sets the focused element's
selected text but **does not trust the API's `.success` return** — Chromium/Electron return success
and silently no-op it. It only takes the AX path when it can read the field value back and confirm it
changed, else **falls back to paste** — so `insert` uses AX on native fields and paste on
web/Electron and never loses text. AX calls carry short messaging timeouts so an unresponsive
target cannot stall the app; a write may land even when it times out, so whenever the field cannot
be read back afterward the insert is reported as failed (text kept for "Paste last dictation")
instead of pasted a second time. Type posts Unicode key events with no success signal, so it is
best-effort with no fallback. The focus-race clipboard fallback (below) overrides whichever method
the mode picks.
- **Permissions:** **Accessibility** (post ⌘V/⌘C and AX reads;
  `kTCCServicePostEvent` for posting, `kTCCServiceAccessibility` for AX, both shown under
  "Accessibility") — which also authorizes the modifier-only trigger event tap (a `.listenOnly` tap
  watching `flagsChanged`, `keyDown`, the mouse-down types and `scrollWheel`) — and
  **Automation/Apple Events** (browser
  URL via AppleScript, per browser). **Input Monitoring is NOT used:** key+modifier chord triggers
  register via `RegisterEventHotKey` (no permission, OS-suppressed) and ESC-to-cancel is a local
  keystroke on the recording HUD. The tap sees the non-modifier events only to discard a modifier-only
  trigger that turned out to be part of a chord or a click; a user-driven scroll discards an arm that has
  not started yet, and never stops a running dictation. It consumes none of them.
- **Principle:** minimize the permission surface. Prefer paste; do **not** require AX-insert if it is
  the *only* reason to ask for a permission. Request **Automation** only when a mode constrains by URL
  (`url_pattern` routing, §4.3).

**Target capture & focus race.** The target (frontmost app and focused element if AX exposes it) is
captured **at trigger time**; an edit-in-place selection is read later, after transcription (§4.3). Because batch + LLM rewrite takes seconds, focus
may move before insertion. KeyScribe verifies best-effort at insert: app/focus change is reliably
detectable; **field-level** change is detectable on native apps but often **only app-level on
Electron**. On mismatch or uncertainty, it **falls back to the clipboard** and a HUD notice rather
than risk inserting in the wrong place.
- **Paste last dictation** — a command to paste the most recent result on demand (the universal
  fallback).
- **Serialized dictations** — a new dictation is queued or rejected while one is still processing; no
  overlapping insertions.

### 4.6 Settings
The pane roster, sidebar order, information architecture, progressive-help contract, and control
behavior are normative in `ui_design.md` §7 and `ui_components.md` (`SettingsDestination` is the
roster in code). Three settings carry architecture rather than presentation:
- **Warm-up / eviction tier:** governs STT-model residency *and* idle microphone warm-up together
  (Fastest = model kept loaded + mic held warm; Balanced = both released after an idle timer;
  Frugal = model freed each dictation + mic opened only while dictating). The Agent natural voice
  (`KokoroVoice`) follows the same tier through `SpokenResultOutput`: Fastest loads it at launch and keeps it;
  Balanced loads it when a reply starts and frees it after the idle timer; Frugal frees it after each reply.
  A Preview Voice or an install counts as a use and is freed the same way (`SpokenVoiceModel.onVoiceUsed`).
  Critical memory pressure and turning spoken replies or agents off free it under any tier.
- **AI Services (BYOK):** **named LLM connections** — each a `(name, provider, model, auth method,
  params)`. Hosted providers use a `key_ref` into Keychain. OpenAI-compatible endpoints additionally
  support no auth for local/no-auth servers or a token command that mints a bearer token on demand;
  generated tokens are cached in memory only and never persisted. Modes reference a connection by
  name; multiple connections allowed.
- **Modes:** a focused mode editor for common behavior plus read-only notes for advanced TOML-only
  behavior, such as additional trigger keys; each mode persists as a **TOML** file. Schema and the referenced config files are
  specified in `config_schema.md`.

### 4.7 Local history
Optional, **on-device only** (a **`history/` directory with one JSONL file per day**, append-only),
never synced. A **simple retention policy** bounds it (delete day-files older than N days). Per-mode "exclude from
history." Password-field dictations are never written to history, regardless of the global or
per-mode setting. A field whose type KeyScribe cannot tell is treated as a normal field.

**Stored per entry:** raw transcription, the mode used, the **exact prompt sent to the LLM**, and the
**final text pasted/inserted**. History can be searched, summarized, and exported as Markdown, plain
text, or JSON (one JSON object per line, saved with a `.jsonl` extension). **Audio is never stored.** The stored prompt carries the **tokens**
(⟦SN:…⟧), not their originals — the **redaction map is never stored** — but the raw transcription and
final insert do contain the real values, so for sensitive work the lever is **disabling history** for
that app/mode (per-mode "exclude from history").

**History is also a correction surface:** from a history entry the user can quickly define a
**replacement** or **dictionary** entry to fix what was misheard — the common "that came out wrong,
never again" loop.

A **standalone correction panel** also covers this fast loop outside History: a global shortcut (or
the menu's **Add to Vocabulary…**) opens a small vocabulary panel with stacked
**Word or heard phrase** and **Use instead (optional)** fields. Leaving **Use instead** empty saves a
dictionary term; filling it in saves a global replacement. Turning on regex makes this
replacement-only and requires **Use instead**, avoiding an ambiguous empty replacement. The first
field is **pre-filled from the current selection** when text is selected in the target app. Once a
replacement value is entered, the panel offers **Add & Replace Selection** so the saved correction can
also fix the currently selected text.

### 4.8 Dictation feedback
- **Sound** on dictation start and end.
- **Floating HUD** — small, clear, and **movable** on screen. Shows a **live voice indicator** (input
  level), **whether the cloud is involved** (a BYOK LLM rewrite is part of this dictation), and a
  processing state while the LLM runs. Consistent with the visual language (`principles.md` §6).

HUD states, data-boundary wording, and fallback behavior are normative in `ui_design.md`.

**Recording limit.** One take is bounded. The wait after release scales with the model's real-time
factor, and memory stays small (a 15-minute take is tens of megabytes of samples), so the global bound
(`RecordingLimit.backstopSeconds`) is a backstop for a forgotten or stuck take. Long-take accuracy is a
property of the model, not a given — some engines chunk long audio and some decode the whole take in
one pass — so a model whose accuracy collapses on long takes carries its own lower limit (`SpeechModelInfo.maxRecordingSeconds`), set from the
long-take measurements in `docs/reference/stt_benchmarks.md`, and a take stops at whichever is lower —
re-measure before raising either. The backstop must also stay inside every engine's input ceiling:
Qwen3-ASR drops audio past 20 minutes, so its adapter refuses such a take rather than transcribing part of
it. The limit bounds the wait, never the user's words — **reaching it commits the take exactly as a
release would; recorded speech is never discarded.** It follows that:

- **Warn before it lands.** For the final stretch (`limitWarningSeconds`) the recording HUD counts down
  (`ui_design.md` §5). It is visual only: a warning sound would be recorded into the take, and the
  "Other audio" setting may have lowered or muted output anyway.
- **A take the limit stopped is inserted without the AI rewrite.** It ends mid-thought, and a rewrite
  would present the fragment as finished (a closing, a smoothed-over last sentence) and make the user
  wait before they can continue. The locally processed text is inserted; the HUD says the rewrite
  was skipped only if one was due. A whole-utterance replacement or blank result never needs a
  rewrite. A take the user ends themselves, however long, rewrites as usual.
- **A take the limit stopped is never submitted.** A mode's submit keystroke would send an unfinished
  message, and sending cannot be undone, so the text is inserted and left for the user to finish.
- **Edit-in-place stopped by the limit changes nothing.** A cut-off instruction must not drive a
  destructive edit, so the selection is left untouched. What was said is still kept: it is written to
  History (when History applies to the dictation), and the error points there only once the write
  is confirmed.
- **History and diagnostics mark a limit stop.** The entry carries `stopped_at_limit`, and a skipped
  rewrite is recorded as local text kept with the reason, so a limit stop is never mistaken for a
  release.

Silence-based auto-stop is a non-goal (§1) and stays one: the limit is the only automatic stop.

### 4.9 First-run & onboarding
- **Progressive permissions** — request the minimum to start (dictation + paste); ask for
  context-reading only when a feature that needs it is enabled.
- **Seeded example modes** — first launch installs a few helpful example modes so the value is
  immediate and the user has working templates to learn from. Examples demonstrate generic
  capabilities, not hardcoded app identities (`config_schema.md`).

---

## 5. Technology choices

- **Language/UI:** Swift + SwiftUI (menu-bar app, settings window). Native for perf, accessibility
  APIs, and optional Apple SpeechAnalyzer access on macOS 26+.
- **STT:** **FluidAudio** (Parakeet TDT v3 + pyannote diarization, CoreML/ANE); **WhisperKit** for
  Whisper; system `SpeechAnalyzer` (`SpeechTranscriber`, falling back to `DictationTranscriber`) for
  Apple; **speech-swift / Qwen3ASR** (MLX) for Qwen3-ASR.
  (Fork/pin details in `docs/development/areas/dependencies.md`.)
- **Audio:** a device-pinned AUHAL input unit (`HALInputUnit`) for capture — it never changes the
  macOS default input; other audio is ducked while dictating and while agent replies or answers are read aloud
  (`other_audio` = quiet / mute / unchanged, quiet by default) via Core Audio; outputs the user marked in
  `outputs_left_unchanged` are not lowered by a dictation.
- **Global hotkeys / insertion:** CGEvent (`kTCCServicePostEvent`) for paste keystroke; Accessibility
  (`kTCCServiceAccessibility`) for context reading and optional AX insert; `RegisterEventHotKey`
  (Carbon) for chord triggers.
- **LLM:** thin BYOK client over OpenAI/Anthropic/Gemini/OpenAI-compatible HTTP APIs; hosted-provider
  keys in Keychain; OpenAI-compatible endpoints can use no auth, a Keychain-backed bearer token, or
  a command-generated bearer token cached in memory until its expiry/default TTL.
- **Storage (file-based, no DB):**
  - **Modes → TOML files** (one per mode) — human-readable, hand-editable, diff-friendly, naturally
    data-driven (`principles.md` §2).
  - **History → `history/` directory, one JSONL file per day** (append-only) — greppable, streamable;
    retention drops old day-files.
  - **Global dictionary & replacements → TOML.**
  - **Replacement use counts → `usage/replacements.json`** — per-rule counts and day-level dates, no
    dictation text, kept regardless of the History setting (`config_schema.md` "Replacement usage").
  - **Shared prompt fragments → `fragments/` directory, markdown + YAML frontmatter.**
  - **LLM connections → TOML** (key material in Keychain, referenced by id; command-generated
    tokens in memory only).
  - **STT weights → `models/` dir** under the support root (runtime-downloaded, never committed,
    backup-excluded; §4.1).
  - **What each provider endpoint accepted → two JSON files beside the support root**
    (`RequestAdaptationCache`, `WireAPIOverrideCache`, attached at launch; `.shared` is in-memory until
    then): field choices and the wire, keyed by connection id, model, base URL, wire, and reasoning setting;
    no content, and no credential beyond what a base URL itself carries. Stamped with the app version; a
    different version starts empty. Outside the watched config tree so a write never
    reloads config.
  - **Redaction/verbatim maps → in-memory only**, never persisted.
  - No SQLite (simple architecture, YAGNI). Revisit only if history search outgrows line-scanning
    JSONL.
- **Distribution & updates:** direct distribution, **notarized** (Developer ID) — **not** Mac App
  Store, whose App Sandbox restricts the AX APIs KeyScribe depends on. The menu-bar update badge +
  "Update Available…" item and the `AppUpdater` injection seam are built. The public app updates via
  **Sparkle 2, EdDSA-verified** over a redacted-free, content-free version check: the adapter lives in
  its own `KeyScribeSparkle` library target that only the public app target links, and is injected only
  for the `.production` variant, so dev and downstream white-label builds link no Sparkle and supply
  their own update path — the update mechanism is an isolated seam, not baked into shared code.
- **License: GPLv3.** Compatible with the deps (Apache-2.0 and MIT code flow into a GPLv3 project;
  weights are runtime-downloaded *data*, not linked code, so the source tree stays clean), and it
  permits selling notarized binaries provided corresponding source is offered. Every app artifact
  carries the GPLv3 `LICENSE`, `THIRD-PARTY-NOTICES.md`, and the license/notice files supplied by its
  resolved dependencies. The component index covers source dependencies, supporting downloads such as
  **Silero VAD**, and production-only binaries such as **Sparkle**; prebuilt artifacts identify their
  incorporated components separately (NemoTextProcessing is a prebuilt Rust xcframework statically
  linked through FluidAudio, so the FluidAudio license is not the complete binary notice). **CC-BY-4.0 attribution is surfaced in-app** for Parakeet weights and pyannote. Weights
  download at runtime and are never committed. No CLA.

### 5.1 Config schema versioning & migration
Every persisted config file (**modes, LLM connections, dictionary/replacements, general settings**)
carries a **`schema_version`**.
- On load, older files are normalized by an **idempotent read transform** before decoding. A migration
  is not a one-time on-disk step: a read-only file can remain at its old schema version until the user
  edits or saves it, and the current decoder/migration path must understand every still-supported old
  version directly. Where a file type needs shared migration steps, it runs them through the shared
  migration runner before type-specific decoding.
- A file from a **newer** version than the app understands is **not silently downgraded** — the app
  surfaces it and leaves it untouched.
- KeyScribe does **not** rewrite files solely because a read migration ran, and it does **not** write
  pre-migration backups today. Any future destructive or write-on-migrate path must add an explicit
  backup or recovery step.
- User-editable files are **validated** on load; invalid files surface a clear error rather than being
  silently dropped.
- **Last-known-good recovery:** every clean mode decode is copied to a recovery store
  (`<support>/lkg/modes/`, outside the watched tree). A malformed mode file falls back to its prior
  good copy — in memory first, then the disk copy when memory has nothing (the file was already
  malformed **at launch**) — so one bad hand edit never makes a mode disappear. A recovered system mode
  is normalized like a decoded one, so a recovery copy cannot lift its locked settings. A malformed
  vocabulary or connections file keeps its previous in-memory version, or runs empty when none loaded.
  A re-seed/reset clears the store so it cannot resurrect a removed mode.
- **Recovery never touches the file.** The malformed file stays on disk exactly as the user left it,
  system modes included. Each write path re-reads its file at write time and refuses when it no longer
  decodes — mode, vocabulary and connections edits, and `settings.toml` — so a file broken since the
  last reload is caught too. A mode running on its recovery copy is read-only in the Modes pane. The
  Direct file is rewritten only to force back a locked setting, and never while it carries a key the app
  does not read.
- **Reporting:** recovery is never silent. A load failure shows in the menu status, the Settings problem
  indicator, and the Advanced pane; one introduced by an external edit while no dictation runs also
  gets an idle Error HUD (`ui_design.md` §5). The message names the file and the parser's line, and says
  the previous version is still in use only when one is ("ignored until fixed" otherwise).
- Every config file KeyScribe writes ends with a newline, so a table appended by hand or with `>>`
  starts on its own line.
- **Keys nothing reads are reported, not rejected.** A key the decoder never reads (usually a typo, so the
  edit silently does nothing) is reported as an advisory naming the key, and the nearest real key when one
  is close; the file still loads. Retired keys are exempt. Detection uses TOMLKit's strict decoding, which
  tracks reads per keyed container, so a type must read each table through one container.
- **Seed reconcile (modes):** schema versioning above upgrades a file's *format*; seed reconcile
  separately carries the **seeded starter catalog** forward as it drifts (renames, new starters, prompt
  revisions) without clobbering edits or resurrecting deletions. It is driven by a **seed ledger**
  (`<support>/lkg/seed-ledger.toml`, beside the LKG store and cleared by the same reset) keyed on a
  **template fingerprint** that excludes the `connection`/`enabled` user-knobs — so a starter the user
  merely connected still matches and stays eligible for an update; only a real template edit diverges.
  Every step fails safe (a wrong guess only ever *skips* a change, never clobbers) and the pass is
  idempotent. Revising a starter's template **requires bumping its
  `seed_version`** — the only signal that carries the change to existing installs. Full step semantics
  (rename / additive / re-baseline / update, ledger bootstrap, deletion honoring) in `config_schema.md`.

---

## 6. Differentiation summary (vs `competitors.md`)

| Capability | KeyScribe | Superwhisper | Wispr Flow | VoiceInk | Apple |
|---|---|---|---|---|---|
| On-device STT available | ✅ (default) | ✅ (opt) | ❌ cloud | ✅ | ✅ |
| Pluggable engines | ✅ multiple | ✅ 2 | ❌ | ✅ 1 | n/a |
| Per-context modes (data-driven) | ✅ | ✅ | ✅ | ✅ | ❌ |
| Staged pipeline (pre/post STT+LLM) | ✅ **unique** | partial | ❌ | ❌ | ❌ |
| Best-effort recognizable-span redaction | ✅ | ❌ | ❌ | ❌ | ❌ |
| Dynamic, state-driven system prompt | ✅ **unique** | ❌ | ❌ | ❌ | ❌ |
| Voice-edit selected text | ✅ | partial | ✅ | ❌ | ❌ |
| BYOK rewrite | ✅ | ✅ | ❌ | ✅ (opt) | ❌ |
| Simple default UX | ✅ goal | ⚠️ complex | ✅ | ⚠️ | ✅ |
