# STT benchmark — reference numbers

> **Read this first.** These numbers are from **one person's voice on a built-in MacBook
> microphone**, recorded twice: once in a quiet room and once with real background noise. Speech recognition is extremely speaker-, accent-, mic-, and
> room-dependent — your ranking *will* differ, and the top models here are close enough that the
> order flips easily. Treat this as a sanity check and a reproduction baseline, **not** a
> leaderboard. To get numbers that reflect *your* setup, record your own corpus — see
> [`corpus/stt/README.md`](../../corpus/stt/README.md).

## Current comparison — no dictionary

**2026-12-17 update:** The app now uses standard Whisper Large v3 on the Neural Engine, Whisper Small on the
Neural Engine, and Parakeet TDT-CTC 110M on CPU. Whisper Large v3's row was re-measured that day as it ships,
on the same Mac and corpora; it replaces Whisper Large v3 Turbo's 6.9% / 8.8%, RTF 0.116. The other rows keep
their original measurements. See the [compute-route measurements](../development/areas/stt-engines.md#compute-units).

As measured, 2026-10-13, every model on the same day and machine, with an **empty dictionary** — what a
new user gets before adding any terms; the two Cohere Transcribe models were added 2026-12-14 on the same
machine and corpora. "Quiet" is `corpus/stt`; "noisy" is the same sentences re-recorded
with real background noise (`corpus/stt-noisy`, see *Noisy environments* below). The accuracy and speed
columns are the labels Settings shows (rules under *Accuracy and speed labels*).

| Model | Quiet | Noisy | Average | Behind best | Accuracy | RTF | Speed |
|---|---|---|---|---|---|---|---|
| Cohere Transcribe 2 | 5.6% | 6.3% | 5.95% | — | Top | 0.167 | Slower |
| Cohere Transcribe 2 Nano | 6.6% | 7.4% | 7.0% | 1.05 | High | 0.022 | Fastest |
| Whisper Large v3 | 6.9% | 8.6% | 7.75% | 1.8 | High | 0.143 | Slower |
| Qwen3-ASR 1.7B | 6.9% | 9.5% | 8.2% | 2.25 | High | 0.039 | Fast |
| Parakeet Ultra | 7.1% | 9.3% | 8.2% | 2.25 | High | 0.009 | Fastest |
| Parakeet Unified 0.6B (English) | 7.4% | 9.8% | 8.6% | 2.65 | Good | 0.009 | Fastest |
| Parakeet TDT v3 | 8.3% | 12.0% | 10.15% | 4.2 | Good | 0.009 | Fastest |
| Whisper Small (English) | 7.7% | 14.4% | 11.05% | 5.1 | Lower | 0.059 | Fast |
| Qwen3-ASR 0.6B | 10.1% | 14.8% | 12.45% | 6.5 | Lower | 0.015 | Fastest |
| Apple Speech | 10.5% | 15.9% | 13.2% | 7.25 | Lower | 0.019 | Fastest |
| Parakeet TDT-CTC 110M (legacy) | 12.0% | 18.9% | 15.45% | 9.5 | Lower | 0.003 | Fastest |

The Cohere models were measured only on an M5 Pro under macOS 27; their speed and behavior on M1–M4 and
under macOS 26 are unverified. Both lose the least to noise of any model here (under a point), and both
cover only 14 languages, which they detect by themselves: speech in any other language comes out as
unrelated text rather than an error. They take no language hint and no prompt, so they cannot use the
dictionary while recognizing speech. They transcribe verbatim rather than in the models' cleaned-up mode. Both run on the Neural
Engine. Cohere Transcribe 2 measured RTF 0.043 on the GPU, but Core ML's GPU path aborted the app on another Mac
under macOS 27.2.1, so it does not use the GPU; its Neural Engine RTF is 0.167 (re-measured 2026-12-15, same Mac and
corpus, same accuracy), and its first transcription after a load is slower than the next, so it runs the warm-up
clip. Nano needs none.

Apple Speech measured 8.7% / 14.2% on 2026-09-25; the drop coincides with macOS 27 but its cause is
unconfirmed.

## With a dictionary — potential benefit for known terms

Whisper and Qwen3 can use the dictionary while recognizing speech; the other models cannot, so in this
recognition-only run their numbers do not change (their final output can still improve through the
after-transcription recovery every engine gets from the dictionary, which this run does not include). This
run gives **each clip exactly the dictionary terms spoken in it** (51 of the 107 clips carry terms; the rest
are unchanged). That is an idealized test: a real dictionary is built up over time, mostly holds terms a
given dictation never says, and may miss the ones it does — and other dictionary contents could move the
result either way. Read these as a best-case illustration of what the dictionary can do for terms it
already knows, not as everyday accuracy.

| Model | Quiet | Noisy | Recall noisy — no dictionary → dictionary |
|---|---|---|---|
| Whisper Large v3 | 5.9% | 8.4% | 80% → 94% |
| Qwen3-ASR 1.7B | 5.9% | 8.0% | 74% → 95% |
| Whisper Small (English) | 6.0% | 11.9% | 66% → 97% |
| Qwen3-ASR 0.6B | 8.2% | 13.2% | 71% → 91% |

Whisper Large v3 was re-measured 2026-12-17 as it ships; Whisper Large v3 Turbo measured 5.7% / 8.2%, 81% → 96%.

## Long dictations

As measured, 2026-10-27, with no dictionary. These numbers set each model's recording limit
(`SpeechModelInfo.maxRecordingSeconds`, below the global backstop in `RecordingLimit`). The "joined"
takes are `corpus/stt` clips joined with 0.7 s pauses, which makes clip boundaries easier than continuous
speech. The "continuous" take is the same sentences read aloud without pauses by macOS's `say` (Samantha,
140 words per minute). Every model in the table transcribed every take through to its last words unless a
cell says otherwise. The Whisper row is Whisper Large v3 Turbo; standard Whisper Large v3, shipped since
2026-12-17, has not been measured on long takes yet and has no recording limit of its own below the backstop.

| Model | 4 min | 8 min | 13.4 min | 15.8 min | Continuous 14.9 min |
|---|---|---|---|---|---|
| Parakeet Ultra | 6.1% | 5.9% | 5.7% | 6.7% | 3.3% |
| Parakeet Unified 0.6B (English) | 5.1% | 5.1% | 5.4% | 6.3% | 3.5% |
| Parakeet TDT v3 | 9.4% | 7.5% | 7.6% | 8.3% | 4.0% |
| Parakeet TDT-CTC 110M (legacy) | 11.9% | 9.1% | 9.1% | 9.4% | 6.2% |
| Whisper Large v3 Turbo | 6.3% | 5.8% | 6.0% | 6.9% | 1.9% |
| Whisper Small (English) | 6.5% | 6.7% | 7.1% | 7.5% | 6.4% |
| Apple Speech | 10.2% | 9.2% | 9.2% | 10.0% | 7.0% |
| Apple Dictation (fallback) | 15.7% | 12.9% | 12.6% | 13.9% | 9.5% |
| Qwen3-ASR 1.7B | 8.5% | 9.8% | 10.5% | 15.2%, drops short words | 98.7%, degenerates |
| Qwen3-ASR 0.6B | 9.7% | 8.8% | 28.2% | 54.5% | 67.3%, degenerates |
| Cohere Transcribe 2 Nano | 4.2% | 6.0% | 5.5% | — | — |
| Cohere Transcribe 2 | 3.9% | 5.5% | 5.1% | — | — |

The Cohere rows were measured 2026-12-14 on the same joined takes, plus a 17.5-minute joined take (the
13.4-minute take, then the 4-minute one), which both transcribed through to the end at 5.3% (Nano) and 4.8%
(Cohere Transcribe 2), and a 12.1-minute continuous `say` take at 2.3% and 2.1%. Neither needs a recording
limit of its own. A 13.4-minute take took about 10 s to transcribe on Nano and about 20 s on Cohere
Transcribe 2.

Past 35 seconds a Cohere model cuts the audio into overlapping windows. FluidAudio measured those windows
losing up to a quarter of long read Japanese and Chinese speech when the language is detected rather than
named, as it is here. Synthetic `say` takes measured 2026-12-14 (2.3 minutes of Japanese, 2 minutes of
Chinese, with and without pauses) lost nothing: at most 1.4% character error rate on either model. Long Japanese
and Chinese dictation still needs a check with real voices.

Transcription is batch only. A streaming path for Apple Speech was measured on 2026-11-11 over 107
real-voice clips (`corpus/stt`): word error rate matched batch (10.5% both ways), and over the 84 clips long
enough to stream, release→text fell from 110 ms to 85 ms. That gain was too small to keep a second path, so
streaming was removed.

Qwen3-ASR decodes a take in one pass, and both sizes degrade past a length the others do not reach. At
10 minutes 0.6B measured 29.2% joined and 23.3% continuous, while 1.7B measured 11.2% and 6.0%, and 4.2%
on a 12-minute continuous take. On the 14.9-minute continuous take both sizes degenerated into word
fragments and stray punctuation partway through; 1.7B kept going until it reached its output budget
(`Qwen3OutputBudget`). Their limits sit at the last
length measured clean: 8 minutes for 0.6B and 12 minutes for 1.7B.

Qwen3's output budget allows 8 tokens per second of audio. Counted with the model's own tokenizer, these
takes used 3.5 tokens per second in English, 2.6 in Chinese (`say` Tingting) and 3.5 in Japanese (`say`
Kyoko). The Chinese and Japanese figures are synthetic speech at the voice's default pace, so they bound
ordinary speech, not the fastest speaker.

## Earlier runs

The tables below are older runs on earlier app versions, kept for their recall, download, and
noise-penalty columns. They do not match the current comparison above.

**Corpus:** 107 clips (the committed `manifest.json` corpus, Tiers 1–3).
**Recorded:** 2026-06-30, single speaker, quiet room, built-in mic, normal pace.
**Metrics:** WER = word error rate (lower is better); recall = dictionary-term recall (higher is
better); RTF = real-time factor (lower is faster; < 1.0 means faster than real time).
Numbers are **as shipped on the recording date above** — the dictionary active with default settings
(after-transcription recovery on every engine, plus recognition bias on the models that supported it
at the time). "Recall — no dictionary" is the
raw engine with an empty dictionary, so the two recall columns show the dictionary's total lift.
Apple Speech is built into macOS and appears in KeyScribe only on macOS 26+. It runs Apple's current
model (**Apple Speech**) where the Mac and language support it, and Apple's earlier dictation model
(**Apple Dictation**) where they do not; both are listed so you can see what the fallback costs. The
Apple rows were measured on the same corpus on 2026-09-25, with the fallback forced by
`--apple-model dictation`.

> **As measured, 2026-06-30.** This run used recognition-time dictionary bias only for the **Whisper
> and Qwen3** models; Parakeet and Apple bias had been removed because they could substitute
> dictionary terms that were never spoken. Which models can bias is a per-model capability that can
> change — Settings ▸ Speech Models is current. Parakeet bias was re-measured on 2026-10-19 and
> stays off for the same reason. The dictionary still
> lifts recall on **every** engine via after-transcription recovery; on the bias-capable models
> recognition bias lifts it further. So the recall gap between the two columns below is the
> dictionary's whole effect, and it is largest on the bias-capable models.

| Model | WER (as shipped) | Recall — with dictionary | Recall — no dictionary | RTF | Download |
|---|---|---|---|---|---|
| Whisper Large v3 Turbo | 5.7% | 0.96 | 0.81 | 0.119 | 632 MB |
| Qwen3-ASR 1.7B | 5.8% | 0.96 | 0.84 | 0.040 | 2.0 GB |
| Whisper Small (English) | 6.0% | 0.97 | 0.78 | 0.063 | 217 MB |
| Parakeet Unified 0.6B (English) | 6.5% | 0.91 | 0.80 | 0.010 | 614 MB |
| Parakeet TDT v3 | 7.1% | 0.89 | 0.77 | 0.014 | 480 MB |
| Qwen3-ASR 0.6B | 8.3% | 0.96 | 0.78 | 0.014 | 1.5 GB |
| Apple Speech | 8.7% | 0.75 | 0.53 | 0.021 | managed |
| Parakeet TDT-CTC 110M | 9.8% | 0.85 | 0.69 | 0.008 | 330 MB |
| Apple Dictation (fallback) | 12.6% | 0.64 | 0.53 | 0.029 | managed |

## Models evaluated and not shipped

Check here before wiring up a new model: a model already set aside needs a reason to reopen, not a re-run.
Each entry names what would reopen it.

### Measured on our corpus and set aside

**Nemotron Unified ASR 0.6B** (`nvidia/nemotron-labs-unified-asr-0.6b`, the FluidAudio CoreML export). A
multilingual sibling of Parakeet Unified: 25 European languages, with punctuation and capitalization. As
measured, 2026-11-12, on FluidAudio `d653a34` (v0.18.3 plus later main commits), same corpora, day, and
machine as its comparison rows, no dictionary, full-precision (fp16) encoder with automatic language:

| Model | Quiet | Noisy | Average | Recall noisy | RTF quiet / noisy | Commands | Download |
|---|---|---|---|---|---|---|---|
| Parakeet Ultra | 7.1% | 9.3% | 8.2% | 77% | 0.009 / 0.013 | 28 / 35 | 630 MB |
| Parakeet Unified 0.6B (English) | 7.4% | 9.8% | 8.6% | 78% | 0.010 / 0.014 | 30 / 35 | 614 MB |
| Nemotron Unified 0.6B | 7.8% | 10.8% | 9.3% | 70% | 0.011 / 0.018 | 30 / 35 | 1.2 GB |

"Commands" is `--commands-check corpus/commands` on the real no-LLM pipeline. Both Parakeet rows matched
the 2026-10-13 comparison exactly, so the newer FluidAudio did not move them. Forcing the English language
prompt instead of automatic detection did not help (7.8% quiet, 11.3% noisy). Silence and hiss transcribed
to clean empty text, and the first inference was not slow enough to need the warm-up clip.

Set aside because it trails both Parakeet models on English, most of all in noise, at twice Parakeet
Unified's download. Its one distinct offer, punctuation in European languages at Parakeet speed, is
already covered more accurately (if more slowly) by Whisper Large v3 Turbo and Qwen3-ASR 1.7B. **What
would reopen it:** a non-English corpus showing it ahead of those models, since this English-only
corpus cannot measure the case it was built for. Upstream measured its int8 encoder losing accuracy on
French, so test fp16 there.

**Nemotron Speech 3.5 (English)** (`nemotron-speech-streaming-en-0.6b`, the streaming model run in batch)
was added and removed on 2026-06-29 because it emitted no punctuation. No measurement of it survives.
Nemotron Unified above is the punctuating successor, so this one has nothing left to reopen.

**Moonshine Base (English)** (`moonshine-base-en`, ONNX Runtime through a prebuilt `Moonshine.xcframework`,
141 MB of model files) shipped from the start and was removed on 2026-09-14. It was the least accurate
model offered: as measured, 2026-06-30, 14.9% WER quiet and 26.7% noisy (an 11.9-point noise penalty),
RTF 0.024, with no recognition bias. Its dependency was also a liability: on 2026-08-13 upstream
re-uploaded the release asset and moved the tag in place, which broke every fresh checkout at
`swift package resolve` (*Upstream dependency mutation* in `docs/development/areas/dependencies.md`).
Upstream can also loop-repeat on short audio. **What would reopen it:** a release that is competitive
with the shipped small models on English and that can be pinned without a mutable binary artifact.

### Passed over without a local run

These were weighed from published numbers only. Vendor figures are the vendor's, not ours.

- **NVIDIA Canary-Qwen 2.5B** was dropped by decision before 2026-06-22. Neither the measurements nor the
  reason survive. A community CoreML conversion exists (`phequals/canary-qwen-2.5b-coreml-*`), so a re-look
  would be an ordinary engine add. **Reopen if** a port runs on Apple silicon at a size worth offering.
- **FluidAudio Phonon-2** (English-only retrain of Parakeet TDT v3), reviewed 2026-10-13. The vendor gives
  2.47% LibriSpeech test-clean WER, behind Parakeet Ultra's 2.13%, at about 360 MB. Ultra shipped instead.
  **Reopen if** a smaller English download is wanted; Phonon-2.5 (multilingual) is a separate release, not
  reviewed as of 2026-11-12.
- **FluidAudio Parakeet Redux** (2-bit Parakeet TDT v3, about 220 MB), reviewed 2026-10-13. The vendor gives
  2.71% / 5.12% LibriSpeech clean / other, behind Ultra's 2.13% / 3.81%. It needs macOS 15 or later and
  takes minutes to compile on its first Neural Engine load. **Reopen if** a small-download option is wanted.
- **Voxtral Mini 3B** (on-device, through speech-swift), reviewed 2026-10-13. It is larger than what ships
  with no evidence that it is more accurate. **Reopen if** a published comparison puts it ahead of
  Qwen3-ASR 1.7B.

## What to read into this (and what not to)

- **The top three are a wash.** 5.7 / 5.8 / 6.0% biased WER is well inside the noise of a
  single-speaker corpus. Don't pick between them on these numbers alone.
- **The dictionary helps on every engine.** Models that support recognition bias steer toward your
  terms as they listen; the rest reach the dictionary through after-transcription recovery, which
  runs on every engine. So a dictionary term is never a no-op — the mechanism just differs by model,
  and Settings ▸ Speech Models says which does which.
- **Everything is faster than real time.** Every RTF is well under 1.0, so on this corpus speed is
  rarely the deciding factor — footprint and accuracy are.
- **The default isn't the most accurate, by design.** Parakeet Ultra is the recommended default
  because it is multilingual, fast, and accurate for its footprint — not because it tops this table.
  "Recommended" means *sensible starting point*, not *highest score*.
- **Parakeet Unified is the only Parakeet that punctuates.** It beats TDT v3 here on accuracy,
  recall, and speed, and it writes punctuation and capitalization — which matters most in modes with
  no LLM rewrite. It is **English-only**, where TDT v3 and Ultra cover 25 languages, which is why
  the default stays multilingual.
- **Parakeet Ultra is a retrained TDT v3 covering the same 25 languages.** It shipped after these
  earlier runs; see the current comparison at the top for its numbers.
- **The lightest model that stays close to the best is usually your answer.** Record Tier 2, run
  `bash corpus/compare.sh`, and read its "lightest that stays close" pick.

## Noisy environments

The same 107 sentences were re-recorded with real background noise (`corpus/stt-noisy` — varied
sources and distances, not one steady hum) and benchmarked identically on the same day as a fresh
clean-corpus run, so the Δ column is an apples-to-apples noise penalty. Same single-speaker caveats
as above, plus one more: noise robustness depends on *which* noise, and this session's mix is one
sample of it.

| Model | WER — quiet | WER — noisy | Noise penalty | Recall — with dictionary (noisy) |
|---|---|---|---|---|
| Qwen3-ASR 1.7B | 5.7% | 7.9% | +2.2 pts | 0.97 |
| Whisper Large v3 Turbo | 5.7% | 8.1% | +2.4 pts | 0.96 |
| Parakeet TDT v3 | 7.1% | 10.8% | +3.7 pts | 0.87 |
| Whisper Small (English) | 6.0% | 11.9% | +5.9 pts | 0.99 |
| Qwen3-ASR 0.6B | 8.3% | 13.2% | +4.9 pts | 0.92 |
| Apple Speech | 8.7% | 14.2% | +5.5 pts | 0.74 |
| Parakeet TDT-CTC 110M | 9.8% | 18.1% | +8.3 pts | 0.72 |
| Apple Dictation (fallback) | 12.6% | 29.6% | +17.0 pts | 0.47 |

- **The Cohere models lose the least to noise.** Measured later on the same two corpora, both lose under
  a point (see the current comparison). In this run Qwen3-ASR 1.7B and Whisper Large v3 Turbo lost
  ~2 points and kept dictionary recall at 96–97%; the other downloadable models lost 3.7–8.3 points.
  Apple Speech's penalty is in line with the smaller downloadable models; its Apple Dictation fallback
  more than doubles its error rate.
- **Noise-suppression preprocessing was tested and rejected.** Running the noisy clips through
  three denoisers (DeepFilterNet3, RNNoise, a Demucs-based enhancer) before transcription made
  accuracy *worse* on every model worth using — modern speech models are trained on noisy audio,
  and enhancement artifacts cost more than the noise they remove. KeyScribe therefore does not
  denoise your microphone, on purpose. You can re-test this yourself: denoise the `stt-noisy`
  WAVs into a copy of the folder, benchmark it, and compare with `compare-conditions.sh` below.
- **The dictionary keeps working in noise.** After-transcription recovery lifted recall at least as
  much on the noisy takes as on quiet ones (e.g. Parakeet TDT v3 71% → 87%).

Reproduce with your own noise: record the twin corpus (`bash corpus/record.sh --dir stt-noisy`),
benchmark both dirs, then `bash corpus/compare-conditions.sh corpus/stt corpus/stt-noisy` for the
paired per-engine ΔWER, worst-degrading clips, and dictionary-term flips.

## Accuracy and speed labels

Settings shows each model's accuracy and speed as a label rather than a number, because a single-voice
measurement is a sanity check, not a score. Both labels are graded **against the best model offered**
(legacy models excluded), not against a fixed scale, so the top label always means "no current model in
this list does noticeably better" — never "a better model exists that we are not offering". A legacy model
can still beat the bar — the legacy Parakeet TDT-CTC 110M processes faster than the Fastest group's anchor —
because it is being phased out and must not set the standard the current models are measured against.

**Accuracy.** Average the model's **no-dictionary WER** on the quiet and noisy corpora, then take how many
points it trails the most accurate offered model:

| Label | Points behind the best |
|---|---|
| Top accuracy | 1 or fewer |
| High accuracy | up to 2.5 |
| Good accuracy | up to 5 |
| Lower accuracy | more than 5 |

**Top accuracy means roughly tied in our tests**, not a ranking within the group: one speaker cannot
separate models a point apart. Choose among them by speed, languages, punctuation, or dictionary use.

The label assumes no dictionary because a new user has none and builds one gradually, after real misses —
a per-clip dictionary would grade every model on terms the user has not added. What the dictionary adds is
shown beside the accuracy label instead, on the models that use it while recognizing speech. Every other
model still uses the dictionary to fix near-miss spellings after transcription.

**Speed.** Divide the model's real-time factor on the quiet corpus, with an empty dictionary, by the
fastest offered model's. (`--benchmark` times the dictionary-on pass, so the dictionary-capable models were
timed on a copy of the corpus with its dictionary terms removed; for every other model the two passes are
the same code path.)

| Label | Times slower than the fastest |
|---|---|
| Fastest processing | 2.5× or less |
| Fast processing | up to 8× |
| Slower processing | more than 8× |

This is warm-engine processing time over the audio, not the user's full wait after they stop talking —
it excludes model loading and the rest of the pipeline — so the label says "processing" and never claims
seconds.

Each catalog entry (`SpeechModelCatalog.all`) stores its measured average WER and real-time factor, and
the labels are computed from them by this rule, so a label cannot be set by hand. Re-measure when a model is
added or an engine dependency moves. A new best model can lower other models' labels; that is the scale
working, not a regression. Apple Speech is graded on Apple's current model, not its fallback, which only
scores lower.

## Reproduce on your own voice

```bash
bash corpus/record.sh --tier T2   # record the ranking-grade tier (record more later for T3 precision)
./make-app.sh                        # bundles the MLX shaders Qwen3 needs
bash corpus/compare.sh            # ranked report over the engines you have installed
```

`compare.sh` writes the raw per-engine numbers to `corpus/stt/results.json` (gitignored — it's
your voice) and prints a ranking plus best-accuracy / lightest-that-stays-close / fastest picks.
Full methodology, corpus tiers, and recording guidance are in
[`corpus/stt/README.md`](../../corpus/stt/README.md).
