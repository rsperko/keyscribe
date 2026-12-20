# Cloud speech models — findings

Whether a cloud speech model understands English spoken with an accent clearly better than the best
on-device model, fast enough for dictation. This study set its evaluation criteria before measuring
on 2026-12-18. For the app's separate opt-in cloud transcription choice, see [Privacy](../../PRIVACY.md).

The local results this compares against are in `accent_findings.md`. The tool is
`corpus/accents/cloud.py` (`corpus/accents/README.md`).

## What the benchmark may send

Only three public sets may be uploaded to a cloud model: GLOBE (CC0), VCTK (CC BY 4.0) and SD-QA
(Apache 2.0), plus silence and noise the tool generates itself. L2-ARCTIC, AfriSpeech, recordings made with
the voice kit and anyone's own voice are never sent. The tool refuses any clip whose source is not one of
the three sets before it sends anything.

## The bar (written 2026-12-18, before the first cloud request)

A cloud model passes only if all of these hold:

1. **Accuracy.** On SD-QA speakers whose recorded first language is not English, its speaker-mean
   normalized WER is at least 1 point lower than Cohere Transcribe 2's, and the lower end of the 95%
   speaker-bootstrap interval of that difference is above 0. Both are measured in the same run on the
   clips both scored, with the tournament's normalization, per-speaker pooling and bootstrap
   (`corpus/accents/tournament.py`).
2. **Speed.** Over one 10-second clip per SD-QA speaker, the 90th-percentile wall time from this Mac is at
   most 3 seconds: upload, processing and the full response, one request at a time, over a connection
   already open (as the app opens it while the user speaks).
3. **No invented text.** It returns nothing on generated digital silence (1, 2, 3, 5 and 7 s) and white
   noise (3 s at 1%, 2% and 5% of full scale, 6 s at 2%).
4. **Reliability.** Fewer than 1% of its requests fail after one retry.

Reported alongside, not part of the bar: the same comparison against Parakeet Ultra (the default), the
SD-QA speakers who speak English as a first language, and the native-English controls GLOBE and VCTK.

No language hint, prompt vocabulary or rewrite is given to any model, local or cloud. A generative model
gets one fixed instruction to transcribe verbatim.

## Models

Measured 2026-12-18 from an Apple M5 Pro on macOS 27.0.1, with Cohere Transcribe 2 and Parakeet Ultra run on the
same clips the same day:

- OpenAI `gpt-transcribe` (OpenAI's current transcription model), `gpt-4o-transcribe` and
  `gpt-4o-mini-transcribe` (both scheduled to shut down on 2027-02-26).
- Google `gemini-transcribe-1` (Gemini's transcription model), `gemini-3.8-flash` (the current Flash model)
  and `gemini-4-carbon` (the most capable Gemini model), the latter two asked to transcribe verbatim.

## Results

Measured 2026-12-18. SD-QA: 33 speakers, 528 clips, 12 of the speakers with a first language other than
English. VCTK: 18 speakers, 288 clips. GLOBE: 15 speakers, 240 clips. Every model scored every clip; no
request failed. Word error rate is the speaker-mean normalized WER. Wall times are per clip from this Mac;
the on-device models have no network time to compare.

### Verdict

No cloud model clears the bar.

| Model | Better than Cohere on second-language speakers | 10 s clip, p50 / p90 | Silence | Verdict |
| --- | --- | --- | --- | --- |
| `gemini-transcribe-1` | 0.68 points (95% interval −0.64 to 2.05) | 0.63 / 0.73 s | nothing invented | Fail: accuracy |
| `gemini-3.8-flash` | 0.90 points (−0.16 to 1.90) | 1.75 / 2.14 s | invented text on all 9 | Fail: accuracy, silence |
| `gemini-4-carbon` | 2.12 points (0.59 to 3.80) | 2.69 / 3.97 s | invented text on 5 of 9 | Fail: speed, silence |
| `gpt-transcribe` | −1.21 points (−2.95 to 0.18) | 0.61 / 0.78 s | nothing invented | Fail: accuracy |
| `gpt-4o-transcribe` | −5.56 points (−11.01 to −1.71) | 0.64 / 1.37 s | invented text on all 9 | Fail: accuracy, silence |
| `gpt-4o-mini-transcribe` | −0.97 points (−2.86 to 0.68) | 0.46 / 0.69 s | nothing invented | Fail: accuracy |

Against Parakeet Ultra, the default, every Gemini model is clearly better on second-language speakers:
3.35, 3.57 and 4.80 points, each with an interval above zero. The OpenAI models are not: `gpt-transcribe`
1.47 points and `gpt-4o-mini-transcribe` 1.71, both with intervals that reach below zero, and
`gpt-4o-transcribe` 2.88 points worse.

### Word error rate per set

| Engine | SD-QA second-language | SD-QA other speakers | VCTK | GLOBE |
| --- | --- | --- | --- | --- |
| Cohere Transcribe 2 (on device) | 6.63% | 3.92% | 0.75% | 0.88% |
| Parakeet Ultra (on device) | 9.30% | 5.26% | 0.98% | 1.65% |
| `gemini-transcribe-1` | 5.95% | 3.75% | 1.49% | 2.14% |
| `gemini-3.8-flash` | 5.73% | 3.08% | 2.31% | 1.84% |
| `gemini-4-carbon` | 4.51% | 2.76% | 6.09% | 2.91% |
| `gpt-transcribe` | 7.83% | 4.37% | 1.47% | 1.67% |
| `gpt-4o-transcribe` | 12.18% | 3.52% | 1.54% | 2.43% |
| `gpt-4o-mini-transcribe` | 7.59% | 3.67% | 1.58% | 1.88% |

Wall time per SD-QA clip (mean 4.6 s of audio, four requests at a time), p50 / p90: `gemini-transcribe-1` 0.49 / 0.61 s,
`gemini-3.8-flash` 1.65 / 2.09 s, `gemini-4-carbon` 2.56 / 3.75 s, `gpt-transcribe` 0.47 / 0.65 s,
`gpt-4o-transcribe` 0.59 / 1.27 s, `gpt-4o-mini-transcribe` 0.35 / 0.54 s.

On the native-English controls every cloud model is worse than Cohere Transcribe 2. `gemini-4-carbon` is the
worst there because it rewrites what it hears into a likelier sentence ("Hartley should know." became "Heartly
Shaw", "I learned that only yesterday." became "I learnt that on the internet.").

### Silence and noise

`gemini-transcribe-1` returned nothing on all nine clips. The two general models, given the same instruction to
reply with nothing when there is no speech, made text up:

- `gemini-3.8-flash`: "Let's say, okay, I will find a solution for this. How can I find a solution for this?"
  (1 s of silence), "111.4", "that it is completely likely", "1 2 3 4", "and as the line grew longer", and on
  noise "Hello.", "I would argue that", "he was", "You".
- `gemini-4-carbon`: "Can you show me which ones are ready to go in the dryer?" (1 s of silence), "A", two
  sentences in Hindi, and "We must work closely with the people of those countries, not because they are
  perfect, they never are." (7 s of silence).
- `gpt-4o-transcribe`: one or two words on every clip, mostly in other languages ("Perdido.", "Přeji si mluvit.",
  Arabic and Japanese).

`gpt-transcribe` and `gpt-4o-mini-transcribe` returned nothing on all nine.

Without a language hint, `gpt-4o-transcribe` also wrote accented English speech out in another language or
script: "Where did Archduke Ferdinand get assassinated" came back in Irish, and "When was Major League Baseball
founded" in Urdu script. That is most of its second-language error; an English language hint would likely
remove it, but the bar gives no model a hint.

### Cost

$2.57 in all: `gemini-transcribe-1` $0.23, `gemini-3.8-flash` $0.16, `gemini-4-carbon` $1.18,
`gpt-transcribe` $0.39, `gpt-4o-transcribe` $0.41, `gpt-4o-mini-transcribe` $0.21.

### What this supports

- Gemini's speech model is fast enough and invents nothing, but it is not clearly better than Cohere
  Transcribe 2 on second-language speakers, and it is worse on native English.
- OpenAI's speech models are fast but no better than Cohere Transcribe 2 on second-language speakers.
- A general model asked to transcribe is better on accented speech but makes text up from silence, which a
  dictation app cannot ship.
- For a user with an accent, the measured gain from the cloud over the default is mostly the gain Cohere
  Transcribe 2 already gives on the Mac.
