# Voice Commands speech check

This kit tests spoken macOS actions such as “switch to Finder” and “run Daily Report.” It is not
`corpus/commands/`, which tests editing and formatting commands inside dictation. Record the prompts
in your own voice before using the results for the Voice Commands rollout decision. A synthetic run
can reveal recognition failures but does not establish how the commands work with a human speaker.

## Record and replay

From the repository root, using a built KeyScribe development bundle and installed speech models:

```bash
bash corpus/record.sh --voice-commands --status
bash corpus/record.sh --voice-commands
bash corpus/voice-commands/check.sh
```

The recorder skips existing WAVs unless you name clip IDs to rerecord. Your WAVs are gitignored.
The check defaults to Parakeet Ultra (`parakeet-ultra`). Use `--engines parakeet-ultra,parakeet` to
compare both installed models, `--typed-only` to check the phrases without recording anything, and
`--dir <folder>` to replay copies or subsets of the reviewed manifest with different audio. Set
`KEYSCRIBE_BIN` to point to an already-built CLI binary if it is not in `KeyScribeDev.app` at the
repository root. The target Mac needs Finder running and the named macOS apps installed. Depending
on what is running, “open Notes” can preview “Open Notes” or “Switch to Notes”; both resolve to the
same app, so the expectation matches the app name and context rather than the verb.

## What the check does

The check copies `fixture/` into a temporary config directory and passes that directory to every
CLI invocation. Typed previews must match the manifest before the check runs the audio benchmark.
The audio table shows what each engine heard and the resulting `resolution:` line. A changed
transcript is marked **misheard** and not sent to the resolver; only differences in case,
punctuation, and whitespace are allowed. A matching transcript that fails its preview is a
resolution failure. Any failure makes the check exit nonzero.

The CLI previews actions only: it does not open or switch apps, follow links, or run the fixture
script. The suite deliberately excludes phrases that need browser tabs or app sidebars, including
HTTP(S) saved places: previewing a web place can read tabs to see whether it is already open. The
saved places exercise an app target and a non-HTTP deep link instead. Unreviewed phrases and
misheard targets are withheld so the live resolver cannot fall through to tab or sidebar lookups.
