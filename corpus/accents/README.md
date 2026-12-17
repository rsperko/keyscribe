# Accented-English tournament

Compares the speech engines on English spoken with an accent, per speaker, and checks whether letting
each speaker pick an engine from a few of their own clips beats one fixed engine. The findings and the
bar a change has to clear are in `docs/reference/accent_findings.md`.

Nothing here ships. The audio and transcripts stay on this Mac: `data/` and `corpus/received/` are
gitignored, and the public sets are licensed for this kind of local evaluation only (the ledger below).

## Data

`python3 corpus/accents/fetch.py <dataset>|all` builds one folder per public set under `data/`, each a
`manifest.json` plus flat 16 kHz mono wavs, 16 clips per speaker, every clip labelled with its speaker
and accent group. It checks free disk before each download and skips what is already there.
`python3 corpus/accents/fetch.py ledger` prints the licence ledger.

- AfriSpeech-200 is gated: request access on its Hugging Face page and wait for the publisher's
  approval before `fetch.py afrispeech` can fetch it.
- Common Voice now needs a sign-in, so its accent labels come through GLOBE, a CC0 set derived from it
  with enhanced, resampled audio.

A speaker recorded with the voice kit (`voice-kit/README.md`) lands as its own folder under
`corpus/received/accents/` and joins the tournament as is: one folder, one speaker, its group taken
from the accent the speaker gave. A clip whose speaker departed from the script can carry the words
actually said in its manifest entry's `spoken` field, which the benchmark scores against instead of
`text`.

## Run

```sh
KS=./KeyScribeDev.app/Contents/MacOS/KeyScribe
$KS --benchmark corpus/accents/data/l2arctic --engines <ids>
python3 -B corpus/accents/tournament.py corpus/accents/data/* corpus/received/accents/* --json report.json
python3 -B corpus/accents/rewrite.py <folders> --engine parakeet-ultra --out <cache dir>
```

- `--benchmark` writes `results.json` beside the manifest. Every requested engine-and-clip pair ends
  scored or in `failures`, and the run exits non-zero when any pair failed. `KeyScribe --help` lists the
  benchmark-only arms (English pinned, Whisper without temperature fallback).
- `tournament.py` audits every pair first, splits speakers into a half that chooses the best fixed
  engine and a half that judges it, and compares the default, the best fixed engine, each speaker's
  pick from their own enrollment clips, and each speaker's best engine on the held-back clips.
- `rewrite.py` sends the judging speakers' held-back transcripts through the shipped cleanup rewrite
  on the local oMLX connection, and refuses a connection that is not on this Mac.

Tests: `python3 -B corpus/accents/test_tournament.py`.
