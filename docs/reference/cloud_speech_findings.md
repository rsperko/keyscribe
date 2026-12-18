# Cloud speech models — findings

Whether a cloud speech model understands English spoken with an accent clearly better than the best
on-device model, fast enough for dictation. The answer decides whether KeyScribe offers cloud
transcription as a deliberate opt-in. Nothing here changes the app: transcription stays on the Mac.

The local results this compares against are in `accent_findings.md`. The tool is
`corpus/accents/cloud.py` (`corpus/accents/README.md`).

## What may be sent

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

Measured 2026-12-18 on an M-series Mac, Cohere Transcribe 2 and Parakeet Ultra in the same week:

- OpenAI `gpt-transcribe` (OpenAI's current transcription model), `gpt-4o-transcribe` and
  `gpt-4o-mini-transcribe` (both scheduled to shut down on 2027-02-26).
- Google `gemini-transcribe-1` (Gemini's transcription model), `gemini-3.8-flash` (the current Flash model)
  and `gemini-4-carbon` (the most capable Gemini model), the latter two asked to transcribe verbatim.

## Results

Not measured yet.
