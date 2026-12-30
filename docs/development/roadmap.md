# KeyScribe roadmap

KeyScribe's core loop is complete: on-device dictation, atomic insertion, vocabulary and spoken
edits, editable modes, local history, and optional bring-your-own-provider rewrite. The roadmap is
intentionally short. It records work with a concrete user outcome, not a running changelog.

## Next

### Release confidence

- Exercise an installed build through an update and release smoke before calling the distribution
  flow routine.
- Continue visual and keyboard/VoiceOver checks of first run, the menu bar, Settings, HUD, History,
  and error recovery. The interaction contract is
  [`ui_design.md`](ui_design.md); treat it as the source of truth rather than historical UI plans.
- Recheck bb's thread names in its sidebar after each bb update. They are drawn through bb's experimental row
  metadata, which bb can change or drop; dictation does not depend on them.
- Codex is connected as a host through its shared app server, with a hooks plugin for replies and prompts. Before
  promising Stop or Stop and correct for a Codex conversation, check `CodexHost` for them; they were not built when
  Codex was added. Recheck the app server's control socket and the `thread-id` title item after each
  Codex update, since dictation and the conversation in front depend on them.
- OpenCode 2 is reached through its shared background service with nothing installed into it. Reading replies to
  typed prompts, joining drafts, opening background tabs, and starting conversations by voice are not supported.
  After an OpenCode update, recheck the service record, terminal titles and how the rename event distinguishes a
  generated title from one the user set.
- Pi Roam is young and changes fast. After each Pi Roam update run `make test-roam-live` and `make test-roam-plugin` with
  `PI_ROAM_PACKAGE` set. Opening and renaming a conversation from KeyScribe, attaching pictures, and joining a draft already
  in the box are not supported; check `RoamHost` before promising them.
- Recheck GitHub Copilot CLI after updates. Its extension support is experimental; verify launch approval,
  reply boundaries and the front conversation when several share a terminal before shipping.
- Record `corpus/voice-commands` in a real voice and run its check on the recommended speech model; so far
  it has run only on synthetic speech. Check saved web places live in each browser that can list tabs,
  including a denied Automation grant and the first command after install, which waits on the prompt.

### Make the writing loop better

- Improve starter rewrite wording through the eval harness. For example, Cleanup should describe
  filler words as examples rather than an exhaustive list.
- Keep connection and model-management surfaces readable with real long names and degraded states.
- Consider prompt-layout slots only if a concrete power-user workflow needs them; preserve the fixed
  trust boundary between instructions and untrusted context.

### High-value product gaps

- A first-run practice receipt that explains successful insertion and clipboard fallback.
- Intent-first mode creation, portable mode bundles, and cancellable large-model downloads.

## Held decisions

- Speech recognition defaults to on-device. Experimental cloud transcription is off by default;
  when chosen, it applies app-wide with an on-device Backup. Rewrite is a separate opt-in and text
  redaction is not a security boundary or an audio filter.
- Recognition bias is engine-specific: keep the current Whisper/Qwen3 policy unless new distractor
  data clears a different mechanism.
- Do not automatically collect visible screen text for rewrites without new evidence that changes its
  permission and privacy trade-off.
- Prompt changes are eval-gated, the answering prompt included (`evals/rewrite`, `answer` tag).
- Streaming transcription was measured and retired on 2026-11-11. Over 107 real-voice clips
  (`corpus/stt`, Apple Speech) it matched batch accuracy (WER 10.5% both ways); over the 84 clips long
  enough to stream it cut release→text from 110 ms to 85 ms, below the 100 ms gain required to keep it.
  Batch with the press-time prewarm is the only path; reopen only with a measured gain past that bar.
- Voice Commands, including finding items in apps, is a normal feature. Its grammar stays English-only, with
  replacements as the escape hatch. The rule that Voice Commands needs its own shortcut can be relaxed later by
  splitting tap and hold on one key.

## Later, only with a demonstrated need

- OCR for sparse-Accessibility apps, but only with an explicit Screen Recording trust decision.
- Diarization and batch transcription.
- Cross-platform support.

## Invariants

- Preserve the local-first privacy boundary and no-telemetry posture.
- Keep the default path simple; advanced controls are progressive disclosure, not first-run chores.
- Migrate persisted configuration forward safely.
- Test pure behavior before implementation and verify user-facing changes in the app.
