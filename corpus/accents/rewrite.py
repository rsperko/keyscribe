"""Measure the shipped cleanup rewrite on held-back accent clips using local oMLX."""

import argparse
import json
import re
import subprocess
import tempfile
import tomllib
import unicodedata
from collections import Counter, defaultdict
from fractions import Fraction
from pathlib import Path
from urllib.parse import urlsplit

from tournament import available_mean, compare_arms, load, pct, shuffled_clips, table


APP = Path.home() / "scratch/accents/KeyScribeDev.app/Contents/MacOS/KeyScribe"
CONNECTIONS = Path.home() / "Library/Application Support/KeyScribeDev/connections.toml"
MODE = Path(__file__).resolve().parents[2] / "Sources/KeyScribeKit/Mode.swift"


def require_local_connection(path):
    with path.open("rb") as file:
        connections = [c for c in tomllib.load(file).get("connection", []) if c.get("id") == "omlx"]
    if len(connections) != 1:
        raise ValueError(f"Expected exactly one 'omlx' connection in {path}")
    try:
        base = connections[0].get("base_url", "").strip()
        url = urlsplit(base)
        port = url.port
        local = (url.scheme in ("http", "https") and url.hostname in ("127.0.0.1", "localhost")
                 and url.username is None and not url.query and not url.fragment
                 and (port is None or port > 0) and not re.search(r"[\\\s\x00-\x1f]", base))
    except (AttributeError, ValueError):
        local = False
    if not local:
        raise ValueError("Refusing to run: the 'omlx' base_url must be a loopback HTTP(S) URL without credentials")


def cleanup_prompt(path):
    source = path.read_text(encoding="utf-8")
    matches = re.findall(r'\bprompt:\s*("Lightly clean up the dictated text(?:[^"\\\n]|\\.)*")', source)
    if len(matches) != 1:
        raise ValueError(f"Expected one shipped cleanup prompt in {path}")
    return json.loads(matches[0])


def held_back(folders):
    speakers, scores, audit = load(folders)
    arms = compare_arms(speakers, scores, list(audit), default="parakeet-ultra", k=6)
    clips = [(row["speaker"], clip_id, folder) for row in arms["speakers"] if row["oracle"] is not None
             for clip_id, folder in shuffled_clips(row["speaker"], speakers[row["speaker"]]["clips"])[arms["reserved_clips"]:]]
    return clips, [note for note in arms["notes"] if note.startswith("Excluded ")]


def words(text):
    return "".join(" " if unicodedata.category(char) == "Pd" else
                   "'" if char == "’" else
                   char if char == "'" or not unicodedata.category(char).startswith("P") else ""
                   for char in text.lower()).split()


def align(reference, hypothesis):
    rows = [[(j, 0, "I") for j in range(len(hypothesis) + 1)]]
    for i, expected in enumerate(reference, 1):
        row = [(i, 0, "D")]
        for j, actual in enumerate(hypothesis, 1):
            diagonal, above, left = rows[-1][j - 1], rows[-1][j], row[-1]
            match = expected == actual
            row.append(min((diagonal[0] + (not match), diagonal[1] - match, "M" if match else "S"),
                           (above[0] + 1, above[1], "D"), (left[0] + 1, left[1], "I"),
                           key=lambda step: step[:2]))
        rows.append(row)
    counts, matches = Counter(), set()
    i, j = len(reference), len(hypothesis)
    while i or j:
        step = rows[i][j][2]
        counts[step] += 1
        if step == "M":
            matches.add(i - 1)
        i -= step != "I"
        j -= step != "D"
    return tuple(counts[step] for step in "SDI"), matches


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, default=float) + "\n", encoding="utf-8")


def rewrite_clip(app, cache, clip_id, transcript, prompt):
    inputs = {"case": clip_id, "task": "", "inputs": {"transcript": transcript, "modePrompt": prompt}, "checks": {}}
    reply = cache / "reply.txt"
    if reply.is_file():
        if json.loads((cache / "inputs.json").read_text(encoding="utf-8")) != inputs:
            raise ValueError("Cached input changed; use a different --out directory")
        return reply.read_text(encoding="utf-8")
    require_local_connection(CONNECTIONS)
    cache.mkdir(parents=True, exist_ok=True)
    attempt = Path(tempfile.mkdtemp(prefix="attempt-", dir=cache))
    source = attempt / "inputs.json"
    out = attempt / "out"
    out.mkdir()
    write_json(source, inputs)
    try:
        result = subprocess.run([app, "--config-dir", CONNECTIONS.parent, "--prompt-runner", "--connection", "omlx",
                                 "run", "--inputs", source, "--variant", "baseline", "--stage", "shipped", "--out", out],
                                capture_output=True)
        if result.returncode:
            http = re.search(rb"^error: HTTP (\d{3}):", result.stderr, re.MULTILINE)
            status = f" (HTTP {http[1].decode()})" if http else ""
            raise ValueError(f"Prompt runner exited {result.returncode}{status}")
        text = (out / "reply.txt").read_text(encoding="utf-8")
        write_json(cache / "inputs.json", inputs)
        (out / "reply.txt").replace(reply)
        return text
    except (OSError, ValueError) as error:
        (attempt / "failure.txt").write_text(f"{error}\n", encoding="utf-8")
        raise


def summarize(rows, failures):
    totals = defaultdict(Counter)
    directions = Counter()
    directions.update("improved" if row["delta"] < 0 else "worsened" if row["delta"] > 0 else "unchanged"
                      for row in rows)
    for row in rows:
        totals[row["speaker"]].update({"reference": row["words"], "before": sum(row["before_counts"]),
                                       "after": sum(row["after_counts"])})
    before, after = (available_mean(Fraction(values[key], values["reference"]) for values in totals.values())
                     for key in ("before", "after"))
    return {"speakers": len(totals), "clips": len(rows), "wer_before": before, "wer_after": after,
            "difference_points": None if before is None else 100 * (after - before),
            **{key: directions[key] for key in ("improved", "unchanged", "worsened")},
            **{key: sum(row[key] for row in rows) for key in ("repaired", "damaged")},
            "sdi_before": [sum(row["before_counts"][i] for row in rows) for i in range(3)],
            "sdi_after": [sum(row["after_counts"][i] for row in rows) for i in range(3)],
            "failures": failures}


def show(engine, report, rows):
    delta = report["difference_points"]
    print(f"\n## {engine}\n")
    print(f"{report['clips']} clips scored across {report['speakers']} test speakers; {len(report['failures'])} failures.\n")
    table(["Before WER", "After WER", "After − before (points)", "Improved", "Unchanged", "Worsened", "Repaired", "Damaged"],
          [[pct(report["wer_before"]), pct(report["wer_after"]), "n/a" if delta is None else f"{float(delta):+.2f}",
            *(report[key] for key in ("improved", "unchanged", "worsened", "repaired", "damaged"))]])
    print(f"\nPooled S/D/I: {' / '.join(map(str, report['sdi_before']))} before; "
          f"{' / '.join(map(str, report['sdi_after']))} after.")
    for failure in report["failures"]:
        print(f"\n- Failed {failure['speaker']}/{failure['clip']}: {failure['reason']}")
    for title, sign in (("Largest improvements", -1), ("Largest regressions", 1)):
        examples = sorted((row for row in rows if sign * row["delta"] > 0), key=lambda row: -sign * row["delta"])[:10]
        print(f"\n### {title}\n")
        if examples:
            table(["Clip", "WER change (points)", "Reference", "Before", "After"],
                  [[f"{row['speaker']}/{row['clip']}", f"{100 * float(row['delta']):+.2f}",
                    row["reference"], row["before"], row["after"]] for row in examples])
        else:
            print("None.")


def safe_component(name):
    return name not in ("", ".", "..") and Path(name).name == name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folders", nargs="+", type=Path, help="benchmark folders with manifest.json and results.json")
    parser.add_argument("--engine", action="append", required=True, help="engine ID; repeat for multiple engines")
    parser.add_argument("--app", type=Path, default=APP, help="path to the KeyScribeDev executable")
    parser.add_argument("--out", type=Path, required=True, help="directory for cached replies and runner attempts")
    parser.add_argument("--limit", type=int, help="only the first N held-back clips, per engine")
    parser.add_argument("--json", type=Path, help="also write numeric results as JSON (WER fractions, not percents)")
    args = parser.parse_args()
    if args.limit is not None and args.limit < 1:
        parser.error("--limit must be positive")
    try:
        require_local_connection(CONNECTIONS)
        clips, exclusions = held_back(args.folders)
        clips = clips[:args.limit]
        prompt = cleanup_prompt(MODE)
        if not clips:
            raise ValueError(" ".join(["No held-back test clips.", *exclusions]))
        ids = [clip_id for _, clip_id, _ in clips]
        if len(set(ids)) != len(ids):
            raise ValueError("Held-back clip IDs must be unique across folders to cache replies")
        if not all(map(safe_component, [*ids, *args.engine])):
            raise ValueError("Clip and engine IDs must be single path components")
        manifests, transcripts = {}, {}
        for _, _, folder in clips:
            if folder not in manifests:
                manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
                manifests[folder] = {clip["id"]: clip for clip in manifest["clips"]}
                transcripts[folder] = json.loads((folder / "results.json").read_text(encoding="utf-8")).get("transcripts", {})
        args.out.mkdir(mode=0o700, parents=True, exist_ok=True)
    except (OSError, KeyError, ValueError) as error:
        parser.error(str(error))

    report = {}
    print("# Shipped cleanup rewrite on held-back accent clips")
    for exclusion in exclusions:
        print(f"\n- {exclusion}")
    for engine in dict.fromkeys(args.engine):
        rows, failures = [], []
        for speaker, clip_id, folder in clips:
            try:
                clip = manifests[folder][clip_id]
                reference = clip["spoken"] if "spoken" in clip else clip["text"]
                expected = words(reference)
                if not expected:
                    raise ValueError("No reference words")
                before = transcripts[folder].get(engine, {}).get(clip_id, {}).get("unbiased")
                if not isinstance(before, str):
                    raise ValueError("Missing unbiased transcript")
                after = rewrite_clip(args.app.expanduser().resolve(), args.out / engine / clip_id, clip_id, before, prompt)
                before_counts, before_matches = align(expected, words(before))
                after_counts, after_matches = align(expected, words(after))
                rows.append({"speaker": speaker, "clip": clip_id, "reference": reference, "before": before, "after": after,
                             "words": len(expected), "before_counts": before_counts, "after_counts": after_counts,
                             "delta": Fraction(sum(after_counts) - sum(before_counts), len(expected)),
                             "repaired": len(after_matches - before_matches), "damaged": len(before_matches - after_matches)})
            except (OSError, ValueError) as error:
                failures.append({"speaker": speaker, "clip": clip_id, "reason": str(error)})
        report[engine] = summarize(rows, failures)
        show(engine, report[engine], rows)
    if args.json:
        write_json(args.json, report)
    return int(any(row["failures"] for row in report.values()))


if __name__ == "__main__":
    raise SystemExit(main())
