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

It prints no reply text and no phonemes. Before comparing, it checks itself: it renders each sentence twice through
its own copy of the chain and three times through the voice library, and stops when the two do not render alike.
A render whose `d`, `t_en`, `en` or `asr` came back empty from the model is the fault itself: the tool sets it aside,
renders again, and says how often that happened, since it means the Mac shows the fault right now.

## Build

Needs Xcode with its command line tools (`xcrun swift`) and network access the first time, to fetch the voice
library at the revision the app pins.

```sh
make voice-replay
```

The tool is then `scripts/voice-replay/.build/release/voice-replay`.

## Run

Every build of the app keeps the natural voice's models in the same place,
`~/Library/Application Support/KeyScribe/models/kokoro-voice`. The tool stops when that folder holds no installed
voice, or one older than its voice library expects, so it never downloads or updates one. A reply kept with Sounded Wrong or Render Again is under the support folder of the
app that kept it, `~/Library/Application Support/<app name>/history/spoken-replies/<day>/<entry id>/`, as `reply.wav`
and `reply report.txt`, with `render 2.wav` and `render 2 report.txt` beside them for a Render Again.

```sh
R=scripts/voice-replay/.build/release/voice-replay
V="$HOME/Library/Application Support/KeyScribe/models/kokoro-voice"
E="$HOME/Library/Application Support/<app name>/history/spoken-replies/<day>/<entry id>"
"$R" "$V" "$E/reply report.txt" "$E/reply.wav"
"$R" "$V" "$E/render 2 report.txt" "$E/render 2.wav"
```

The second run is a control: a clean render matches `none` in every sentence.

The route comes from the report's `Voice route` line; `--route cpu` or `--route gpu` overrides it. For audio with no
report, pass the phonemes in a file instead: `"$R" "$V" --phonemes phonemes.txt audio.wav [--voice af_heart]`. Such
audio, when it was peak-normalized as a standalone harness may write it, needs `--normalized`; the app writes replies
at their own level.

`--make <variant> <sentence> <out.wav>` writes the reply with that variant in that sentence, to check the tool itself:
replaying that file names that variant.

## Reading the result

Each sentence gets one line per variant: the share of its samples identical to the kept audio, their correlation,
and `BIT-IDENTICAL` when every sample of that sentence matches. The `RESULT` line names, for each sentence, the
variant it matches, or says none does. Some Macs render a longer sentence slightly differently each time, and the
tool says so for such a sentence. When no variant matches a sentence bit for bit, it names a near match if one
variant alone correlates 0.999 or more with the kept audio and every other variant is below 0.9. A reply kept while it was still playing holds only its first sentences; the
tool says so and compares those.

Only a bit-identical or near match names a step. A sentence whose predicted durations differ from the report's is called
out: the difference then starts before the alignment step, or the input differs. When no sentence matches even a
normal render, the tool says this Mac cannot reproduce the reply; a sentence that matches nothing while the others
match changed in a step the tool does not empty.

The tool stops when the report's `FluidAudio` revision is missing or is not one it knows renders like the one it pins (`rendersAlike`, the builds that differ only in the empty step check), since loading the voice with
another build could change the installed models; `--other-library` replays anyway, and the numbers then name no
step. Audio made on another macOS version seldom matches either, and the tool says so. Send the numbers then,
without a conclusion. A sentence longer than one model call is refused, and so is a speaker the natural voice does
not have.
