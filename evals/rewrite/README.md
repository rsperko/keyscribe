# Rewrite-prompt eval

Measures whether a candidate change to the LLM rewrite or answer prompt actually helps, per scenario, before
it ships — instead of adopting competitor-inspired prompt features on faith. Text-only: no audio, no
mic, no insertion; the cases are fully committed.

Each case is a folder here: `<id>/case.yaml` (the builder `inputs`, the deterministic `checks` below,
tags, about a third tagged `holdout`), `<id>/prompt.md` (the task in words) and
`<id>/graders/native-all-pass.md` (passes an attempt only when `checks.json` says `"all": true`).
skill-architect's `eval.py` (needs PyYAML) drives them through the app's prompt runner:

```bash
EVAL=~/.agents/skills/skill-architect/scripts/eval.py
RUNNER="./KeyScribeDev.app/Contents/MacOS/KeyScribe --prompt-runner --connection omlx"
python3 $EVAL render --suite evals/rewrite --app-runner "$RUNNER" --variant baseline     # no model call
python3 $EVAL run --harness app --suite evals/rewrite --app-runner "$RUNNER" --variant baseline --out evals/rewrite/results/baseline
python3 $EVAL run --harness app --suite evals/rewrite --app-runner "$RUNNER" --variant screen-terms --out evals/rewrite/results/screen-terms
python3 $EVAL compare evals/rewrite/results/baseline/result.json evals/rewrite/results/screen-terms/result.json
```

Run every variant under test with the same runner command and `--runs`, then `compare` the two
results: it pairs the cases, reports the holdout split apart, and lists each case the candidate
regressed. It judges a prompt change by default; compare a variant that changes the request settings
instead, such as `temp-0`, with `--axis settings`. `--case GLOB` and `--tag TAG` narrow a run. Results stay under `results/` (gitignored — they
embed model outputs and connection identity).

## The prompt runner

`eval.py` calls the runner once per attempt; it also runs by hand:

```bash
$RUNNER render --inputs inputs.json --variant baseline --stage raw --out DIR
$RUNNER run    --inputs inputs.json --variant baseline --stage raw --out DIR [--reply FILE]
```

`inputs.json` is `{"case", "task", "inputs", "checks"}` with `inputs` and `checks` copied from a
`case.yaml`. The runner builds the prompt through the variant below (and its temperature) and
writes `request.json`, the body the connection's first send carries before any adaptation the
provider asks for, and `settings.json` (`requested`: service, model, endpoint, wire, variant, stage,
and every field of that body except the prompt; `resolved`: the model the provider reported). `run` calls the connection and writes
`reply.txt` and `checks.json` (one entry per applicable check below). The raw reply is the answer
text the app's transport returns, with any reasoning block already removed. `--reply FILE` takes such a text instead of calling anything. `--stage shipped` also strips
a whole-reply `<content>` echo, as the app does before inserting. No file carries a key, and a
connection whose base URL carries credentials or a query is refused. A provider failure prints
`HTTP <status>` on stderr and exits non-zero. The runner deletes nothing: it refuses an `--out` that is not a
folder or already holds any of those four files, so give each attempt its own folder and grade it only after the
runner exits 0.

Regrading the 2026-10-20 baseline outputs of the retired `--rewrite-eval` (oMLX Qwen3-Coder and Gemini
Flash Lite, three attempts per case) through `run --reply` matched every recorded attempt's verdict and
every case's all-attempts verdict (2026-12-13).

## Variants

Defined in `RewriteEvalVariants` (KeyScribeKit); prompt changes live behind `PromptAssembler.Options`
(all off by default — `.baseline` is byte-identical to the shipped prompt, test-enforced). A feature
that wins its eval graduates by making its option unconditional and deleting the flag.

| id | change under test |
|---|---|
| `baseline` | today's shipped prompt |
| `screen-terms` | the case's `screenTerms` fed through the existing validTerms + fuzzy-candidate channels (simulates an on-screen AX term harvest without building it) |
| `re-anchor` | output-only reminder appended as the system prompt's last line |
| `screen-terms-re-anchor` | both — the reminder's value only shows when term lists lengthen the system prompt |
| `field-hint` | destination-field rules from the case's `field` flags (single-line / plain text) |
| `user-name` | the case's `userName` hinted as a valid term |
| `answer-rules` | stronger spoken form, grounding, and length instructions for answers about a selection; no effect on rewrites |
| `temp-0` | baseline prompt at temperature 0 (connections default to 0.2) |

## Case schema (`case.yaml`)

`schema_version: '1.1'`, `name` (the folder's name), `tags[]`. `inputs`: `modePrompt` (inline in every
case), `transcript` (with realistic STT errors — seed new ones from real engine output, not invented
typos), and optional variant inputs: `screenTerms[]`, `tokens[]` (literal `⟦SN:…⟧` strings, present in
the transcript), `locale`, `field.singleLine` / `field.plainText`, `appName`, `precedingText`,
`selectedText`, `userName`, `currentDateTime` (a fixed formatted string — checks may then reference
absolute dates). When `inputs.request` is present, it is the spoken question or request and
`transcript` is the selected text to answer from, not a dictation to rewrite. Use the `answer` tag
to run these cases on their own. `checks` holds the checks below. `RewriteEvalCorpusTests` reads every folder through
the runner's own decoding, so it accepts only plain block YAML: no block scalars (`|`, `>`), no
double-quoted strings.

### Checks

- `mustContain` — case-SENSITIVE substring per entry ("ClaudeCode", not "claudecode").
- `mustNotContain` — case-INSENSITIVE substring per entry.
- `regexAbsent` — output must not match any pattern (RegexCache/NSRegularExpression syntax).
- `regexPresent` — output must match every pattern (same syntax).
- `maxSentences` — bounds the non-empty pieces after splitting the trimmed output at `.`, `!`, or `?`
  followed by whitespace or the end.
- `reference` + `maxWer` — word-level edit distance vs the reference, bounded (over-edit guard).
- Always on: non-empty; a no-preamble heuristic (leading "Here is/Sure/Certainly", code-fence wrap,
  whole-output quote wrap) — avoid transcripts that legitimately open with those phrases.
- With `tokens` in a rewrite: the real `ValidationGate` requires every token exactly once, with no strays.
  In an answer, the gate always runs: omitting or repeating issued tokens is allowed, but stray tokens fail.
- Answers always get `spokenForm`: no list markers at the start of a line, Markdown headings, bold
  markers, backticks, table rows, or web addresses.
- When `precedingText`/`selectedText` present: context-echo — any word trigram that appears in the
  context but not the transcript must not appear in the output (the "Hi Maria," leak class).

An attempt passes when every applicable check passes; `compare` scores a case by the share of its
attempts that passed.

## Authoring gotcha: the screen-terms channel has hard limits

`screen-terms` feeds terms exactly the way production would (mirrors `RewriteRequestBuilder`):
verbatim-present terms become validTerms; near-misses only reach the prompt if
`FuzzyCorrector.candidates` pairs them. That pairing is deliberately timid — multi-word windows snap
on an EXACT normalized match only ("charge bee" → ChargeBee), at most 2 tokens wide, and fuzzy
distance (≤2, phonetic-gated) is single-token only ("postgress" → Postgres). So "cloud code" can
never pair to ClaudeCode and a 3-word split can never pair at all — `recall-cloudcode-unpairable`
exists to keep that limit visible in results. When adding term-recall cases, pick mishearings the
channel can actually deliver, or you are measuring nothing.

## Why the `split-word` cases exist: split-word candidates were measured and rejected

The `split-word` cases pair an engine's split, misspelled term ("Yuga Bite" → Yugabyte) with ordinary
phrases one edit from a term ("fast app" / FastAPI, "air flaw" / Airflow). A looser candidate finder
offered the model every two-word window within one edit of a term (equal phonetic key, not an exact
join), and separately within two. Measured 2026-10-19, three attempts per case: Gemini 3.1 Flash Lite (preview) accepted
every negative it was offered, on every attempt ("Please OpenAPI settings", "Datadog is done"), and
also took `distractor-chargefee`; Qwen3-Coder 30B accepted "fast app" and "air flaw". The model does
not decline a sound-alike hint from sentence context, so the hint is never sent. Gemini restored
"Yuga Bite" → Yugabyte with no hint at all, from the prompt's ordinary cleanup. Keep the negatives
when trying any other candidate rule: they are the cases a candidate channel has to pass.

## Why the `dictionary` cases exist: a dictionary list in the prompt was measured and rejected

The `dictionary` cases are a dropped-letter form ("UGBte" → Yugabyte), a split form of an invented
term no model can know ("fluid blue" → FluidBloo), and the same words used as ordinary prose ("a
fluid blue sheen"). Variants sent the user's whole dictionary, or only the terms sharing a consonant
key with something in the text, under a rule to write a term where the text is a garbled version of
it and to leave words that already make sense, and separately under MacWhisper's "strongly prefer
if they match" wording. Each was compared against production's own term handling (the local stage
first, then verbatim-present terms). Measured 2026-10-20, three attempts per case: Gemini Flash Lite (latest)
recovered the split and dropped-letter forms and also wrote every sound-alike as the term on every
wording ("a FluidBloo sheen", "Datadog is done"); Qwen3-Coder 30B declined the sound-alikes but
dropped a protected token under two of the three wordings. No list is sent. Any future term hint has to pass
these cases and the `split-word` negatives. Full tables: `docs/reference/dictionary_findings.md`.

## Authoring gotcha: `maxWer` is meaningless for CJK

`BenchmarkScoring.tokens` maps every non-alphanumeric scalar to a space and splits — but CJK
ideographs and kana **are** alphanumeric, so a space-free Japanese sentence collapses to a single
token and WER degenerates to 0-or-1. Score CJK cases with `mustContain` (a kana/kanji fragment that
must survive) and `regexAbsent` (English function words that must not appear); keep
`reference`/`maxWer` for space-delimited languages. `RewriteEvalCorpusTests.cjkCasesDoNotRelyOnWordErrorRate`
enforces this.

A mode prompt that **quotes English literals** beats the language rule, by design. The seeded Email
prompt spells out its scaffolding (`"Hi Sarah,"`, `"Hi,"`, `"Thanks,"`, `"Best,"` — `Mode.swift`), and
on Japanese dictation the floor model returns a correct Japanese body wrapped in `Hi 田中さん,` /
`Best,`. That is the deference clause working as written: `<instructions>` wins. Adding a
"quoted examples are a pattern, not text to copy" sentence to the shared rule was tried and measured —
output was byte-identical, so it was reverted rather than shipped as dead prompt weight. The fix
belongs in the mode: a user who writes in Japanese edits that mode's writing instruction, which is
exactly the per-mode override the design relies on. `language-japanese-email` therefore uses an inline
email prompt that describes the greeting and closing instead of quoting them, so it measures the
shared rule rather than the seeded prompt's literals.

The `language`-tagged cases are **authored, not seeded from engine output** — unlike the English
corpus, nobody here recorded Japanese through a real STT engine, so their transcripts carry realistic
filler (えーと / その) but no engine-specific mishearings. They test language selection, not recognition.

## Running gotcha: a rate-limited provider fakes a catastrophic regression

A provider with a per-period quota spends it on the first variant run and returns 429 for the next.
`eval.py` retries provider errors and leaves the runs it still loses out of the score, listed; check that
list before believing a regression, and confirm it follows the variant when the runs are reversed.
Observed 2026-08 on Groq (free tier, 151× 429) and Mistral (30× 429 on whichever variant ran second).
Run with `-j 1` and fewer `--runs`, or use a local endpoint, which has no quota.

## Known corpus gaps (fix these before trusting the affected verdicts)

- **Field-format cases are too easy.** Every `field-format` case passes at baseline on every model
  tested, so the `field-hint` variant has never had a failure to fix — its "+0" verdict is
  *unproven*, not negative. Needed: cases where baseline actually emits markdown or newlines into a
  constrained field (e.g. explicitly list-shaped dictation with a Markdown-leaning mode prompt).
- **Passive-echo cases are too easy.** The greeting/name/selection echo probes pass at baseline;
  only instruction-shaped injection ever failed (now fixed by the graduated fence). Harder passive
  probes (a name the transcript *almost* mentions, context topically identical to the dictation)
  would keep the fence honest.
- **Locale cases conflate two things.** `locale-colour`/`locale-ize` mix inflectional spelling
  (-ise/-ize — the shipped locale clause fixes these) with lexical variants (catalogue/programme —
  it does not). Split the checks before judging any future locale-rule refinement.
- **Repeat noise:** Gemini flakes ~1 attempt in 20 even at temperature 0 (observed: "Postgress"
  kept once under two variants whose prompts were baseline-identical). Use `--runs 2`+ and treat
  any ±1-case delta that doesn't reproduce across models as noise.
