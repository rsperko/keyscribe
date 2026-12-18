# Accented English — findings

What has been measured about recognizing English spoken with an accent on the shipped engines, and
the bar a change has to clear. The question this file answers first: which engine understands
accented English best, and does letting each person pick an engine from a few of their own clips
beat one good default?

**2026-12-17 update:** The app now ships standard Whisper Large v3; the Whisper rows below were measured on
Whisper Large v3 Turbo, which shipped at the time.

## The go bar (written 2026-12-17, before the first tournament run)

A per-speaker engine pick is worth building only if all of these hold on the tournament below:

1. **Accuracy.** The engine picked from 6 of each speaker's own clips beats the best single engine by
   at least 1 point of normalized WER, averaged per speaker over the clips held back from the pick, on
   speakers held out from choosing that single engine.
2. **No new false matches** on `corpus/distractors` for any engine configuration the pick could choose
   that does not already ship.
3. **No command failures** on `corpus/commands` for those configurations.
4. **No text invented from silence**: a `--raw` silence and hiss sweep and `corpus/blips` produce no new
   lexical output for those configurations beyond what the engine guide already records.

The same bar judges an English setting for an engine that detects the language itself: it ships only
if it clears items 2 to 4 and helps the tournament.

## The tournament

Every catalog engine, no dictionary, no rewrite. Speakers, not clips, are split: half the speakers in
each accent group choose the best single engine, the other half judge it. Each judging speaker's clips
are split into 6 enrollment clips and the rest held back. Four arms are compared on the held-back clips:
Parakeet Ultra (the default), the best single engine, the engine each speaker's enrollment clips pick,
and each speaker's best engine on the held-back clips themselves (the ceiling no pick can pass).

## Result (measured 2026-12-17): no per-speaker pick; Cohere Transcribe 2 understands accents best

91 speakers, 1,473 clips: 24 L2-ARCTIC speakers (Arabic, Mandarin, Hindi, Korean, Spanish and Vietnamese
first languages), 33 SD-QA speakers (eleven English dialects), 18 VCTK speakers (six regional varieties),
15 GLOBE speakers (six regional varieties) and one Arabic-English speaker recorded with the voice kit.
46 speakers chose the best single engine, 45 judged it. Read speech, no dictionary, no rewrite, on an
M-series Mac, measured 2026-12-17.

| Arm, on the judging speakers' held-back clips | Normalized WER, speaker mean |
|---|---:|
| Parakeet Ultra, the default | 6.03% |
| Best single engine, chosen by the other speakers: Cohere Transcribe 2 | 4.51% |
| Engine picked from each speaker's first 2 clips | 5.61% |
| Engine picked from each speaker's first 6 clips | 5.69% |
| Each speaker's best engine on the held-back clips (ceiling) | 3.55% |

**The bar fails at item 1.** The 6-clip pick is 1.18 points *worse* than the best single engine (95%
speaker-bootstrap interval 0.53 to 1.97 points worse), not 1 point better. Six short clips do not tell
the engines apart for one speaker: the pick matched each speaker's best engine for 9 of 45 speakers.
The ceiling shows a per-speaker choice has room (about 1 point), but a few clips cannot find it.

Every engine, speaker-mean normalized WER over all 91 speakers' clips:

| Engine | All | L2-ARCTIC | SD-QA | GLOBE | VCTK | Voice kit |
|---|---:|---:|---:|---:|---:|---:|
| Cohere Transcribe 2 | 4.4% | 8.6% | 4.9% | 0.9% | 0.7% | 5.7% |
| Cohere Transcribe 2 Nano | 5.6% | 10.5% | 6.1% | 1.4% | 1.2% | 9.8% |
| Qwen3-ASR 1.7B | 5.6% | 10.7% | 6.4% | 1.3% | 0.9% | 6.7% |
| Parakeet Unified 0.6B (English) | 5.6% | 11.0% | 6.1% | 1.6% | 0.7% | 9.8% |
| Parakeet Ultra | 5.6% | 9.9% | 6.7% | 1.6% | 1.0% | 11.2% |
| Whisper Large v3 Turbo | 6.5% | 11.9% | 7.0% | 2.0% | 1.8% | 9.2% |
| Parakeet TDT v3 | 6.7% | 11.5% | 8.3% | 1.9% | 1.0% | 11.0% |
| Qwen3-ASR 0.6B | 7.5% | 13.3% | 8.4% | 2.8% | 1.9% | 13.1% |
| Apple Speech | 7.7% | 13.4% | 8.6% | 3.4% | 1.9% | 12.9% |
| Parakeet TDT-CTC 110M | 8.4% | 14.3% | 9.7% | 3.4% | 1.5% | 20.7% |
| Whisper Small (English) | 8.7% | 15.0% | 9.9% | 3.3% | 2.2% | 15.1% |

- Among L2-ARCTIC's second-language speakers, Cohere Transcribe 2 leads for Arabic, Korean, Spanish and
  Vietnamese first languages, ties Parakeet Ultra for Mandarin (10.7% and 10.9%), and trails it for Hindi
  (4.9% against 4.0%). Its leads over the next engine are largest for Vietnamese (16.8% against
  20.3%), Arabic (9.8% against 11.3%) and Spanish (5.5% against 7.0% for Parakeet Unified 0.6B).
- It is also the slowest engine here: a real-time factor of 0.2 to 0.5 on the public sets and 1.3 on
  the voice-kit speaker, against Parakeet Ultra's 0.01 to 0.03 on the same runs. A 10-second dictation
  takes seconds with it rather than a fraction of one.
- GLOBE and VCTK are near the floor for every good engine: regional first-language English is not where
  accents cost accuracy. Second-language speakers are.
- L2-ARCTIC and VCTK read published sentence sets that engines may have seen in training, and GLOBE's
  audio is enhanced, so absolute numbers flatter the engines. The comparison between engines holds.

### Pinning the language to English does not help, and invents text from silence

| Arm against its own engine on the same clips | Change in WER |
|---|---:|
| Qwen3-ASR 1.7B, English pinned | 0.11 points better |
| Qwen3-ASR 0.6B, English pinned | 0.05 points better |
| Cohere Transcribe 2, English pinned | no change |
| Cohere Transcribe 2 Nano, English pinned | no change |
| Whisper Large v3 Turbo, no temperature fallback | no change |

With English pinned, Qwen3 writes words into digital silence and hiss, and Cohere Transcribe 2 into
silence, where their automatic setting writes nothing: "I'm gonna go ahead and put that in the middle." (Cohere 2, 2 s of silence), "So,
I'm going to go ahead and start with the first one." (Qwen3 1.7B, 5 s of silence). On the silent and
breath presses in `corpus/blips`, pinned Qwen3 writes "The.", "Oh." or "Okay." where the automatic
setting mostly writes nothing (0.6B) or a Chinese hesitation mark (1.7B). Pinned Cohere Transcribe 2 and
Nano each write "Thank you." on a silent double press where their automatic setting writes nothing. The
sweep covered the 24 `corpus/blips` clips whose recordings are on this Mac. Pinning fails item 4 and helps
nothing, so engines keep detecting the language themselves.
Whisper without temperature fallback gives the same transcripts as with it, on speech and on silence.

### The shipped rewrite does not repair accent errors

The default cleanup prompt (no dictionary, no candidate list) on the judging speakers' held-back clips,
through a local model (Qwen3-Coder 30B on oMLX), measured 2026-12-17. WER here is a plain lowercase word
match, not the normalized WER above, so the before column differs slightly from the arms table:

| Transcripts from | WER before | WER after | Words repaired | Words damaged |
|---|---:|---:|---:|---:|
| Parakeet Ultra | 6.0% | 8.1% | 20 | 98 |
| Cohere Transcribe 2 | 4.3% | 6.7% | 6 | 90 |

It does fix some sound-alike mistakes from context ("Danube walls" to "Danube Waltz", "Astenbil" to
Istanbul), but it also reorders sentences and drops clauses the speaker said. Part of the damage is the
prompt doing its job (it removes "scratch that" self-corrections the reference keeps), so WER overstates
the harm. But it also answered a dictated question instead of cleaning it up at least once ("Berlin was founded in
1240."), and the rewrite is no substitute for a better engine on accented speech. Cloud models were
measured separately on the public sets only, since these recordings never leave this Mac
(`cloud_speech_findings.md`).

## What this supports

- Do not build a per-speaker engine pick from a few enrollment clips.
- For accented English, the measured answer is Cohere Transcribe 2, at a large speed cost. Whether to
  point second-language speakers at it is a product choice this file does not make.
- Keep automatic language detection for Qwen3 and Cohere.
- New voice-kit speakers join the tournament with no code change (`corpus/accents/README.md`); rerun it
  when a group has enough speakers of its own to judge.
