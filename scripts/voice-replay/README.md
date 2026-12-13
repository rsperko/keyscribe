# Voice replay

Finds which step of the natural voice came back empty in a reply that sounded wrong. It reads the report kept beside
the reply, renders each sentence normally and with one step's output emptied, and says which version is
bit-identical to the kept audio. On the same Mac, macOS version, voice route and voice library build, the natural
voice renders the same input to the same samples, so a bit-identical match names the empty output exactly.

The variants:

| Variant | Emptied | Same output as emptying |
|---|---|---|
| `none` | nothing: a normal render | |
| `en+asr` | both outputs of the alignment step | `d` and `t_en`, PostAlbert's outputs |
| `asr` | the alignment step's `asr` | `t_en` |
| `en` | the alignment step's `en` | `d` |

It prints no reply text and no phonemes. It first checks that its own render of each sentence matches the voice
library's sample for sample, and stops if it does not.

## Build

```sh
make voice-replay
```

The tool is then `scripts/voice-replay/.build/release/voice-replay`. It builds against the FluidAudio revision the app
pins.

## Run

The voice's models are in `models/kokoro-voice` under the app's support folder. A reply kept with Sounded Wrong or
Render Again is in `history/spoken-replies/<day>/<entry id>/` under the same folder, as `reply.wav` and
`reply report.txt`, with `render 2.wav` and `render 2 report.txt` beside them for a Render Again.

```sh
R=scripts/voice-replay/.build/release/voice-replay
V="$HOME/Library/Application Support/<app name>/models/kokoro-voice"
E="$HOME/Library/Application Support/<app name>/history/spoken-replies/<day>/<entry id>"
"$R" "$V" "$E/reply report.txt" "$E/reply.wav"
"$R" "$V" "$E/render 2 report.txt" "$E/render 2.wav"
```

The second run is a control: a clean render matches `none` in every sentence.

The route comes from the report's `Voice route` line; `--route cpu` or `--route gpu` overrides it. For audio with no
report, pass the phonemes in a file instead: `"$R" "$V" --phonemes phonemes.txt audio.wav [--voice af_heart]`. Audio
that was peak-normalized when it was written, as a standalone harness may do, needs `--normalized`; the app writes
replies at their own level.

`--make <variant> <sentence> <out.wav>` writes the reply with that variant in that sentence, to check the tool itself:
replaying that file names that variant.

## Reading the result

Each sentence gets one line per variant: the share of its samples identical to the kept audio, their correlation,
and `WHOLE FILE BIT-IDENTICAL` when every sample of the reply matches. The `RESULT` line names the bit-identical
variants. Audio made on another macOS version, route or voice library build seldom matches bit for bit; there the
variant with by far the highest correlation is the answer. A reply longer than one model call per sentence is refused.
