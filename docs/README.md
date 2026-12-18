# KeyScribe Documentation

Start with the shortest path that matches what you are trying to do.

## Use KeyScribe

- [What you can say](cheat_sheet.md) — a desk reference for spoken edits, formatting, navigation,
  and agent commands, grouped by context ([print a PDF](../BUILD.md#print-the-voice-cheat-sheet)).
- [Getting Started](getting_started.md) — first dictation, reliability, vocabulary, spoken edits,
  optional rewrite, modes, history, and advanced setup.
- [Privacy](../PRIVACY.md) — what stays on your Mac, what can leave it, and the limits of
  best-effort redaction.
- [FAQ](../FAQ.md) — first-run blockers, permissions, model choice, and troubleshooting.
- [Troubleshooting](troubleshooting.md) — collect a diagnostic snapshot with `--diagnose`, and work
  out why dictated text did not appear where you expected.

## Configure KeyScribe

- [Advanced Configuration](reference/advanced_configuration.md) — practical file-level examples for
  routing, submit keys, guest clipboards, mouse triggers, and mode-local vocabulary.
- [Recording-state socket](control_state_socket.md) — let a Stream Deck key, menu-bar tool or script
  show whether KeyScribe is recording.
- [Config Schema](reference/config_schema.md) — complete TOML schema for settings, connections,
  modes, fragments, dictionary, replacements, history, and model storage.

## Compare Speech Models

- [STT Benchmarks](reference/stt_benchmarks.md) — reference model numbers and how to read them.
- [Dictionary Findings](reference/dictionary_findings.md) — what has been measured about
  dictionary recovery and term hints, and the rules the measurements support.
- [Accented English Findings](reference/accent_findings.md) — which speech model understands
  accented English best, and why KeyScribe does not pick a model per speaker.
- [Cloud Speech Findings](reference/cloud_speech_findings.md) — whether a cloud speech model understands
  accented English clearly better than the best model on the Mac, and the bar it has to clear.
- [Speech Corpus](../corpus/README.md) — reproducible recording manifests and harnesses.
- [STT Corpus Guide](../corpus/stt/README.md) — record your own clips and rank models against your
  voice.

## Build And Contribute

- [Build](../BUILD.md) — local builds, dev/release variants, signing, permissions, and release flow.
- [Contributing](../CONTRIBUTING.md) — invariants, test expectations, and PR conventions.
- [Development Design](development/design.md) — architecture and product contract.
- [UX Design](development/ui_design.md) and [UI Components](development/ui_components.md) — app
  interaction and component contracts.
- [Roadmap](development/roadmap.md) — remaining work and parked ideas.
