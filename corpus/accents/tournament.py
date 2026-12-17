"""Score an offline accent tournament from KeyScribe benchmark JSON."""

import argparse
import hashlib
import json
import random
from collections import Counter, defaultdict
from fractions import Fraction
from pathlib import Path
from statistics import fmean, mean, quantiles


SEED = "keyscribe-accent-tournament-v1"
WER = "werNormalizedUnbiased"
COUNTS = ("refWordsNormalized", "subNormalizedUnbiased", "delNormalizedUnbiased", "insNormalizedUnbiased")


def stable_hash(domain, speaker):
    return hashlib.sha256(f"{SEED}:{domain}:{speaker}".encode()).digest()


def speaker_splits(groups):
    by_group = defaultdict(list)
    for speaker, group in groups.items():
        by_group[group].append(speaker)
    return {
        speaker: "test" if len(members) == 1 or i % 2 else "dev"
        for members in by_group.values()
        for i, speaker in enumerate(sorted(members, key=lambda s: (stable_hash("split", s), s)))
    }


def shuffled_clips(speaker, clips):
    ordered = sorted(clips)
    random.Random(stable_hash("clips", speaker)).shuffle(ordered)
    return ordered


def has_counts(row):
    return all(row.get(field) is not None for field in COUNTS)


def wer(rows):
    if not rows:
        return None
    if not all(map(has_counts, rows)):
        return mean(Fraction(row[WER]) for row in rows)
    ref, substitutions, deletions, insertions = (sum(row[field] for row in rows) for field in COUNTS)
    return Fraction(substitutions + deletions + insertions) / ref if ref else None


def available_mean(values):
    present = [value for value in values if value is not None]
    return mean(present) if present else None


def load(folders):
    speakers, scores, audit = {}, defaultdict(dict), {}
    loaded = [
        (folder, json.loads((folder / "manifest.json").read_text(encoding="utf-8")),
         json.loads((folder / "results.json").read_text(encoding="utf-8"), parse_float=Fraction))
        for folder in dict.fromkeys(path.resolve() for path in folders)
    ]
    engines = sorted(set().union(*(
        results.get("engines", {}).keys() | results.get("clips", {}).keys() | results.get("failures", {}).keys()
        for _, _, results in loaded
    )))
    for engine in engines:
        audit[engine] = {"scored": 0, "failed": [], "unaccounted": []}
    for folder, manifest, results in loaded:
        clips, failures = results.get("clips", {}), results.get("failures", {})
        for clip in manifest["clips"]:
            clip_id = clip["id"]
            if "speaker" in clip:
                speaker = clip["speaker"]
                metadata = manifest["speakers"][speaker]
                group, dataset = metadata["group"], metadata["dataset"]
            else:
                speaker = manifest["speakerID"]
                group, dataset = manifest["speaker"]["accent"], "received"
            entry = speakers.setdefault(speaker, {"group": group, "dataset": dataset, "clips": set()})
            if (group, dataset) != (entry["group"], entry["dataset"]):
                raise ValueError(f"Conflicting group or dataset for speaker {speaker}")
            key = (clip_id, folder)
            if key in entry["clips"]:
                raise ValueError(f"Duplicate clip ID in {folder}: {clip_id}")
            entry["clips"].add(key)
            for engine in engines:
                row = clips.get(engine, {}).get(clip_id)
                failure = failures.get(engine, {}).get(clip_id)
                if failure is not None:
                    audit[engine]["failed"].append({"folder": str(folder), "clip": clip_id, "reason": failure})
                elif row and row.get(WER) is not None:
                    scores[engine][key] = row
                    audit[engine]["scored"] += 1
                else:
                    audit[engine]["unaccounted"].append({"folder": str(folder), "clip": clip_id})
    return speakers, scores, dict(sorted(audit.items()))


def split_rates(rows):
    if not rows or not all(map(has_counts, rows)):
        return None, None
    ref, sub, delete, insert = (sum(row[field] for row in rows) for field in COUNTS)
    errors = sub + delete + insert
    return ([Fraction(n) / errors for n in (sub, delete, insert)] if errors else None,
            100 * Fraction(insert) / ref if ref else None)


def engine_rankings(speakers, scores, engines):
    groups = sorted({entry["group"] for entry in speakers.values()})
    main = [engine for engine in engines if "@" not in engine]
    common = set.intersection(*(set(scores[engine]) for engine in main)) if main else set()
    table = []
    for engine in engines:
        values, rows = {}, []
        for speaker, entry in sorted(speakers.items()):
            available = [scores[engine][key] for key in sorted(entry["clips"] & common) if key in scores[engine]]
            values[speaker] = wer(available)
            rows.extend(available)
        split, insertions = split_rates(rows)
        table.append({"engine": engine, "wer": available_mean(values.values()),
                      "groups": {group: available_mean(values[s] for s in values if speakers[s]["group"] == group)
                                 for group in groups},
                      "scored_clips": len(rows), "scored_speakers": sum(v is not None for v in values.values()),
                      "sdi_error_shares": split, "insertions_per_100": insertions})
    return sorted(table, key=lambda row: (row["wer"] is None, row["wer"], row["engine"]))


def paired_extras(speakers, scores, engines):
    table = []
    for engine in sorted(e for e in engines if "@" in e):
        base = engine.split("@", 1)[0]
        common = scores[engine].keys() & scores[base].keys()
        differences, clips = [], 0
        for entry in speakers.values():
            keys = sorted(entry["clips"] & common)
            extra_wer, base_wer = (wer([scores[e][key] for key in keys]) for e in (engine, base))
            if extra_wer is not None and base_wer is not None:
                differences.append(extra_wer - base_wer)
                clips += len(keys)
        table.append({"engine": engine, "base": base, "difference_points": None if not differences else 100 * mean(differences),
                      "speakers": len(differences), "clips": clips})
    return table


def accuracy(differences):
    if not differences:
        return {"decision": "NO-GO", "improvement_points": None, "bootstrap_95_points": None}
    improvement = 100 * mean(differences)
    points = [float(100 * difference) for difference in differences]
    rng = random.Random(f"{SEED}:bootstrap")
    draws = [fmean(rng.choices(points, k=len(points))) for _ in range(2000)]
    cutoffs = quantiles(draws, n=40, method="inclusive")
    return {"decision": "GO" if improvement >= 1 else "NO-GO", "improvement_points": improvement,
            "bootstrap_95_points": [cutoffs[0], cutoffs[-1]]}


def compare_arms(speakers, scores, engines, default, k):
    main = [engine for engine in engines if "@" not in engine]
    ks = sorted({2, 6, k})
    reserved = max(ks)
    splits = speaker_splits({s: entry["group"] for s, entry in speakers.items()})
    held, enroll, notes = {}, {}, []
    for speaker, entry in sorted(speakers.items()):
        keys = shuffled_clips(speaker, entry["clips"])
        missing = [engine for engine in main if not all(key in scores[engine] for key in keys)]
        if missing or not main:
            reason = f"missing main-arm scores ({', '.join(missing)})" if missing else "no main arms"
        elif len(keys) <= reserved:
            reason = f"needs more than {reserved} clips for enrollment and holdback"
        else:
            held_scores = {e: wer([scores[e][key] for key in keys[reserved:]]) for e in main}
            enrollment_scores = {
                n: {e: wer([scores[e][key] for key in keys[:n]]) for e in main} for n in ks
            } if splits[speaker] == "test" else {}
            if None not in held_scores.values() and all(None not in row.values() for row in enrollment_scores.values()):
                held[speaker], enroll[speaker] = held_scores, enrollment_scores
                continue
            reason = "a scoring set has no reference words"
        notes.append(f"Excluded {speaker} from the arms: {reason}.")

    dev = [s for s in held if splits[s] == "dev"]
    test = [s for s in held if splits[s] == "test"]
    fixed = min(main, key=lambda e: (mean(held[s][e] for s in dev), e)) if dev else None
    if not dev:
        notes.append("No eligible dev speakers; best fixed and the accuracy comparison are unavailable.")
    if not test:
        notes.append("No eligible test speakers; held-back test scores are unavailable.")
    if default not in main:
        notes.append(f"Default engine {default} is not a main arm in the input.")

    rows, differences, chosen = [], [], Counter()
    oracle_matches = 0
    for speaker, entry in sorted(speakers.items()):
        values = held.get(speaker, {})
        row = {"speaker": speaker, "group": entry["group"], "dataset": entry["dataset"],
               "split": splits[speaker], "default_wer": values.get(default), "best_fixed_wer": values.get(fixed),
               "picks": {}, "oracle": None}
        if speaker in test:
            oracle = min(main, key=lambda e: (values[e], e))
            row["oracle"] = {"engine": oracle, "wer": values[oracle]}
            for n in ks:
                pick = min(main, key=lambda e: (enroll[speaker][n][e], e != fixed, e))
                row["picks"][str(n)] = {"engine": pick, "wer": values[pick]}
            pick6 = row["picks"]["6"]["engine"]
            chosen[pick6] += 1
            oracle_matches += pick6 == oracle
            if fixed is not None:
                differences.append(values[fixed] - values[pick6])
        rows.append(row)

    test_rows = [row for row in rows if row["oracle"] is not None]
    arms = {
        "default": {"engine": default, "wer": available_mean(row["default_wer"] for row in test_rows)},
        "best fixed": {"engine": fixed, "wer": available_mean(row["best_fixed_wer"] for row in test_rows)},
        **{f"pick@{n}": {"engine": None, "wer": available_mean(row["picks"][str(n)]["wer"] for row in test_rows)}
           for n in ks},
        "oracle": {"engine": None, "wer": available_mean(row["oracle"]["wer"] for row in test_rows)},
    }
    return {"speakers": rows, "arms": arms, "accuracy": accuracy(differences), "notes": notes,
            "dev_speakers": len(dev), "test_speakers": len(test), "reserved_clips": reserved,
            "pick6_counts": dict(sorted(chosen.items())), "pick6_oracle_matches": oracle_matches}


def table(headers, rows):
    for row in (headers, ["---"] * len(headers), *rows):
        print("| " + " | ".join(str(cell).replace("|", "\\|").replace("\n", " ") for cell in row) + " |")


def show_audit(audit):
    print("# Accent tournament\n\n## 1. Audit\n")
    table(["Engine", "Scored", "Failed", "Unaccounted"], [
        [engine, row["scored"], len(row["failed"]), len(row["unaccounted"])] for engine, row in audit.items()
    ])
    for engine, row in audit.items():
        for status in ("unaccounted", "failed"):
            for pair in row[status]:
                reason = f" — {pair['reason']}" if status == "failed" else ""
                print(f"- {status.capitalize()}: {engine}: {pair['folder']}/{pair['clip']}{reason}")


def pct(value):
    return "n/a" if value is None else f"{100 * float(value):.2f}%"


def number(value):
    return "n/a" if value is None else f"{float(value):.2f}"


def show_report(report):
    print("\n## 2. Arms on held-back test clips\n")
    counts = Counter(row["split"] for row in report["speakers"])
    print(f"Speaker split: {len(report['speakers'])} total ({counts['dev']} dev, {counts['test']} test); "
          f"{report['dev_speakers']} dev and {report['test_speakers']} test eligible. Singleton groups go to test.")
    print(f"All arms hold back the same clips after reserving the first {report['reserved_clips']} per speaker.")
    if report["legacy_wer_fallback"]:
        print("Fallback: when a scoring set lacks count fields, WER is the mean of per-clip normalized unbiased WER.")
    for note in report["notes"]:
        print(f"\n- {note}")
    print()
    table(["Arm", "Engine", "Speaker-mean WER"], [
        [arm, row["engine"] or ("n/a" if arm == "best fixed" else "per speaker"), pct(row["wer"])]
        for arm, row in report["arms"].items()
    ])
    result = report["accuracy"]
    interval = result["bootstrap_95_points"]
    ci = "n/a" if interval is None else " to ".join(map(number, interval))
    print(f"\nPick@6 improvement over best fixed: {number(result['improvement_points'])} WER points "
          f"(95% speaker-bootstrap interval: {ci}).")
    requirement = "requires ≥ 1.0 WER point" if interval is not None else "not evaluable"
    print(f"\n**{result['decision']}** — accuracy item only ({requirement}); other bar items are checked elsewhere.")

    print("\n## 3. Engines over all speakers’ clips\n")
    print("Only clips every main-arm engine scored, so a failed clip cannot flatter the engine that failed it. "
          "Extra arms are scored on the same clips where they have scores. "
          "S/D/I are shares of pooled errors; count-based columns need count fields.\n")
    groups = sorted({row["group"] for row in report["speakers"]})
    table(["Engine", "Speaker-mean WER", *groups, "Speakers", "Clips", "S / D / I", "Insertions / 100 ref words"], [
        [row["engine"], pct(row["wer"]), *(pct(row["groups"][group]) for group in groups),
         row["scored_speakers"], row["scored_clips"],
         " / ".join(map(pct, row["sdi_error_shares"])) if row["sdi_error_shares"] is not None else "n/a",
         number(row["insertions_per_100"])] for row in report["engines"]
    ])

    print("\n## 4. Extra arms paired against their base\n")
    table(["Extra", "Base", "Speakers", "Paired clips", "Extra − base (WER points)"], [
        [row["engine"], row["base"], row["speakers"], row["clips"], number(row["difference_points"])]
        for row in report["extra_arms"]
    ])

    print("\n## 5. Per speaker (held-back clips)\n")
    table(["Speaker", "Group", "Dataset", "Split", "Default", "Best fixed", "Pick@6 engine", "Pick@6 WER",
           "Oracle engine", "Oracle WER"], [
        [row["speaker"], row["group"], row["dataset"], row["split"], pct(row["default_wer"]),
         pct(row["best_fixed_wer"]), pick.get("engine", "n/a"), pct(pick.get("wer")),
         oracle.get("engine", "n/a"), pct(oracle.get("wer"))]
        for row in report["speakers"] for pick, oracle in [(row["picks"].get("6", {}), row["oracle"] or {})]
    ])

    print("\n## 6. Pick@6 choices\n")
    table(["Engine", "Chosen"], [[row["engine"], report["pick6_counts"].get(row["engine"], 0)]
          for row in report["engines"] if "@" not in row["engine"]])
    print(f"\nPicked the oracle’s engine for {report['pick6_oracle_matches']} of {report['test_speakers']} test speakers.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folders", type=Path, nargs="+", help="folders containing manifest.json and results.json")
    parser.add_argument("--json", type=Path, help="also write numeric results as JSON (WER as fractions, not percents)")
    parser.add_argument("--default", default="parakeet-ultra", help="default arm engine (default: %(default)s)")
    parser.add_argument("--k", type=int, default=6, help="enrollment size to report alongside 2 and 6 (default: %(default)s)")
    parser.add_argument("--allow-missing", action="store_true", help="report despite unaccounted clip-engine pairs")
    args = parser.parse_args()
    if args.k < 1:
        parser.error("--k must be positive")
    try:
        speakers, scores, audit = load(args.folders)
    except (OSError, KeyError, ValueError) as error:
        parser.error(str(error))
    show_audit(audit)
    if not args.allow_missing and any(row["unaccounted"] for row in audit.values()):
        print("\nUnaccounted pairs; rerun with --allow-missing to report available scores.")
        return 1
    engines = list(audit)
    report = compare_arms(speakers, scores, engines, args.default, args.k)
    report.update(audit=audit, engines=engine_rankings(speakers, scores, engines),
                  extra_arms=paired_extras(speakers, scores, engines),
                  legacy_wer_fallback=any(not has_counts(row) for e in engines for row in scores[e].values()))
    show_report(report)
    if args.json:
        args.json.write_text(json.dumps(report, indent=2, default=float) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
