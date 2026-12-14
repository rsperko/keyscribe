# Voice soak

Renders spoken replies the way the app makes them, for hours, under the Mac's real workload, to catch the natural
voice's empty step: PostAlbert or Alignment handing back outputs that are mostly zeros, which garbles a reply. Each
cycle renders a short name, then a reply, then waits a random idle gap, and rotates its arms:

- **A**: the voice library as the app runs it, with its empty step check, on the default route.
- **B**: the tool's own copy of the same chain without the check, reading outputs the way the library does, on the
  default route.
- **C**, only with `--prior-route`: as A, with PostAlbert under `.cpuAndNeuralEngine` instead of `.cpuOnly`, the route
  the app used before FluidAudio 0.18.7. On some Macs that route fails every PostAlbert call after the first at 48
  tokens, and the soak then stops at calibration.

Alignment is a native copy in every arm, as in the library since 0.18.7.

It renders fixed sentences given as phonemes, so it needs no text, and prints and logs none.

## What it records

Each start of the soak gets its own folder in the output folder, named by the time it started, holding `log.jsonl`
and the WAV of every fault that produced audio. Every render is one line of the log, with the arm or the library that
made it under `renderer`:

- arms A and C: the check's result, `step_check`: which step came back empty, which of its outputs were empty on the
  first read, the highest share of zeros among the checked outputs on that read, the shape (A: both outputs, B: the
  second alone), and how it ended (`not needed`, `fixed by re-read`, `fixed by rerun`, `fell back`). When both steps
  come back empty in one render, the check reports the first of the more severe;
- arm B: the zero share of `d`, `t_en`, `en` and `asr` on the first read, an immediate second read, and a locked read
  after the render (left out when an output's layout allows no locked read), and, for an empty `d` or `t_en`, their
  zero share when PostAlbert runs again with the same inputs. When the
  audio differs from the reference, how far each step's output is from it;
- every arm: the audio's correlation with that arm's reference render, each step's time, the seconds idle before it,
  the memory pressure level, `vm_stat` changes over the render, the process's footprint, the load average and thermal
  state.

A render is a fault when it fails, when its audio differs in length from the reference or correlates under 0.9 with
it, when the check found an empty step, when an output in arm B was empty, or when arm B's rerun of an empty step
failed. Before cycling, it renders each arm's reference next to one render through the library; renders made then are
logged with `"phase": "calibration"`, and faulty ones are tried again.

## Build and run

Needs Xcode's command line tools and, on the first build, network access. The models are the ones the app installed,
in the same folder for every build of the app. The soak stops when they are missing or older than its voice library
expects, and never downloads or updates them; speaking one reply with an up-to-date app brings them up to date.

```sh
make voice-soak
S=scripts/voice-soak/.build/release/voice-soak
"$S" "$HOME/Library/Application Support/KeyScribe/models/kokoro-voice" ~/voice-soak-out
```

It first checks that every arm renders both sentences as the voice library does. Then it runs up to 300 cycles with
a gap of 60 to 600 seconds, and stops after 10 faults in arm A. `--cycles`, `--gap 30-300` and `--until-faults` change
these. The default sentences are a short name and a neutral reply of about ten seconds. `--phonemes file` renders
other sentences instead, one per line, as phonemes: a reply report's `Phonemes:` lines, copied as they are or without
the label. A sentence longer than one model call is refused. Leave the Mac doing its usual work, the app included, and note whether the app
was running.

## Reading it

What each result shows, without proving a cause on its own:

- Arm A's `fixed by re-read`: the output was empty on the first read and whole on a locked read of the same output.
- Arm A's `fixed by rerun`: the locked read was empty too, or could not be taken, and running the step again with the
  same inputs returned it whole.
- Arm A's `fell back`: the step was empty after both; the app reads such a reply with the macOS voice.
- Arm B, without the check: whether the late locked read came back whole, and whether a rerun did.
- Faults in C with none in A and B over a similar number of renders: evidence that PostAlbert under
  `.cpuAndNeuralEngine` (which may still run parts of it on the CPU) is involved; compare the counts before concluding.

Send the `SUMMARY` line, every `FAULT` line, and the run's `log.jsonl`.
