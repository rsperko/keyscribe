# Voice soak

Renders spoken replies the way the app makes them, for hours, under the Mac's real workload, to catch the natural
voice's empty step: PostAlbert or Alignment handing back outputs that are mostly zeros, which garbles a reply. Each
cycle renders a short name, then a reply, then waits a random idle gap, and rotates three arms:

- **A**: the voice library as the app runs it, with its empty step check, on the default route.
- **B**: the tool's own copy of the same chain without the check, reading outputs the way the library does, on the
  default route.
- **C**: as A, with PostAlbert and Alignment on the CPU instead of the Neural Engine.

It prints no text and writes none to its log.

## What it records

Every render is one line of `log.jsonl`:

- arms A and C: the check's result, `step_check`: which step came back empty, which of its outputs were empty on the
  first read, the highest share of zeros among the checked outputs on that read, the shape (A: both outputs, B: the
  second alone), and how it ended (`not needed`, `fixed by re-read`, `fixed by rerun`, `fell back`). When both steps
  come back empty in one render, the check reports the first of the more severe;
- arm B: the zero share of `d`, `t_en`, `en` and `asr` on the first read, an immediate second read, and a locked read
  after the render, and, for an empty output, the zero share when its step runs again with the same inputs. When the
  audio differs from the reference, how far each step's output is from it;
- every arm: the audio's correlation with that arm's reference render, each step's time, the seconds idle before it,
  the memory pressure level, `vm_stat` changes over the render, the process's footprint, the load average and thermal
  state.

A render is a fault when its audio correlates under 0.9 with the reference, when the check found an empty step, or
when an output in arm B was empty. The WAV of every fault that produced audio is kept beside the log.

## Build and run

Needs Xcode's command line tools and, on the first build, network access. The models are the ones the app installed,
in the same folder for every build of the app; the soak stops when they are missing and never downloads them.

```sh
make voice-soak
S=scripts/voice-soak/.build/release/voice-soak
"$S" "$HOME/Library/Application Support/KeyScribe/models/kokoro-voice" ~/voice-soak-out
```

It first checks that every arm renders both sentences as the voice library does. Then it runs up to 300 cycles with
a gap of 60 to 600 seconds, and stops after 10 faults in arm A. `--cycles`, `--gap 30-300` and `--until-faults` change
these. `--reply reply.txt` and `--name name.txt` use other text; the defaults are neutral sentences, and a reply
longer than one model call is refused. Leave the Mac doing its usual work, the app included, and note whether the app
was running.

## Reading it

- Arm A's `fixed by re-read`: the output was whole, but read before it was in place.
- Arm A's `fixed by rerun`: the step left its output unwritten, and running it again wrote it.
- Arm A's `fell back`: the step stayed empty twice; the app reads such a reply with the macOS voice.
- Arm B gives the same split without the check: a late locked read that comes back whole points to the read, a rerun
  that comes back whole while the late read stays empty points to the step.
- Faults in A and B with none in C: running those steps on the Neural Engine is what fails.

Send the `SUMMARY` line, every `FAULT` line, and `log.jsonl`.
