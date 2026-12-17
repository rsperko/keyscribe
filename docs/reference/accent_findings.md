# Accented English — findings

What has been measured about recognizing English spoken with an accent on the shipped engines, and
the bar a change has to clear. The question this file answers first: which engine understands
accented English best, and does letting each person pick an engine from a few of their own clips
beat one good default?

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
