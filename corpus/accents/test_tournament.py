import json
import subprocess
import sys
import tempfile
import unittest
from fractions import Fraction
from pathlib import Path

import tournament


DEFAULT = "parakeet-ultra"
PICK = "whisper"
ORACLE = "apple"
EXTRA = "whisper@no-fallback"
CLIPS = [f"clip-{i}" for i in range(8)]


def score(sub, ref=100, deletion=0, insertion=0):
    return {
        "werNormalizedUnbiased": (sub + deletion + insertion) / ref,
        "refWordsNormalized": ref,
        "subNormalizedUnbiased": sub,
        "delNormalizedUnbiased": deletion,
        "insNormalizedUnbiased": insertion,
    }


class TournamentTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name).resolve()
        self.output = self.root / "report.json"

    def fixture(self):
        folders = []
        splits = tournament.speaker_splits({"kit": "group", "public": "group"})
        for speaker, split in splits.items():
            folder = self.root / speaker
            folder.mkdir()
            folders.append(folder)
            clips = [{"id": clip} for clip in CLIPS]
            if speaker == "kit":
                manifest = {"speakerID": speaker, "speaker": {"accent": "group"}, "clips": clips}
            else:
                for clip in clips:
                    clip["speaker"] = speaker
                manifest = {"speakers": {speaker: {"group": "group", "dataset": "fixture"}}, "clips": clips}
            (folder / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            ordered = tournament.shuffled_clips(speaker, CLIPS)
            errors = {
                DEFAULT: [10] * 8 if split == "dev" else [18] * 6 + [10] * 2,
                PICK: [20] * 8 if split == "dev" else [50] * 2 + [0] * 4 + [9] * 2,
                ORACLE: [30] * 8 if split == "dev" else [30] * 6 + [8] * 2,
                EXTRA: [0] * 8,
            }
            rows = {engine: {clip: score(sub) for clip, sub in zip(ordered, counts)}
                    for engine, counts in errors.items()}
            results = {"engines": dict.fromkeys(rows, {}), "clips": rows}
            (folder / "results.json").write_text(json.dumps(results), encoding="utf-8")
        return folders

    def run_report(self, folders, *options):
        return subprocess.run(
            [sys.executable, "-B", tournament.__file__, "--json", str(self.output), *options, *map(str, folders)],
            capture_output=True, text=True,
        )

    def test_core_pooled_wer_counts_edits_and_weights_by_reference_length(self):
        self.assertEqual(tournament.wer([score(0, 1), score(2, 9, 1, 1)]), Fraction(2, 5))

    def test_core_split_is_deterministic_stratified_and_singletons_are_test(self):
        groups = {"a": "x", "b": "x", "c": "y", "d": "y", "e": "y", "f": "z"}
        split = tournament.speaker_splits(groups)
        self.assertEqual(split, tournament.speaker_splits(dict(reversed(list(groups.items())))))
        self.assertEqual({split[s] for s in "ab"}, {"dev", "test"})
        self.assertEqual({split[s] for s in "cde"}, {"dev", "test"})
        self.assertEqual(split["f"], "test")

    def test_core_dev_selects_fixed_enrollment_selects_pick_and_extra_stays_paired(self):
        result = self.run_report(self.fixture())
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(self.output.read_text(encoding="utf-8"))
        row = next(row for row in report["speakers"] if row["split"] == "test")
        self.assertEqual({row["dataset"] for row in report["speakers"]}, {"fixture", "received"})
        self.assertEqual(report["arms"]["best fixed"]["engine"], DEFAULT)
        self.assertEqual(report["arms"]["pick@2"]["wer"], 0.10)
        self.assertEqual(row["picks"]["6"]["engine"], PICK)
        self.assertEqual(row["picks"]["6"]["wer"], 0.09)
        self.assertEqual(row["oracle"]["engine"], ORACLE)
        self.assertLessEqual(row["oracle"]["wer"], row["picks"]["6"]["wer"])
        self.assertEqual(report["extra_arms"][0]["engine"], EXTRA)
        self.assertEqual(report["extra_arms"][0]["base"], PICK)
        self.assertEqual(report["accuracy"]["improvement_points"], 1.0)
        self.assertEqual(report["accuracy"]["bootstrap_95_points"], [1.0, 1.0])
        self.assertIn("**GO**", result.stdout)

    def test_core_accuracy_go_threshold_is_inclusive(self):
        self.assertEqual(tournament.accuracy([Fraction(1, 100)])["decision"], "GO")
        self.assertEqual(tournament.accuracy([Fraction(999, 100000)])["decision"], "NO-GO")

    def test_core_audit_lists_failures_and_unaccounted_pairs_before_any_scores(self):
        folders = self.fixture()
        path = folders[0] / "results.json"
        results = json.loads(path.read_text(encoding="utf-8"))
        del results["clips"][DEFAULT][CLIPS[0]]
        del results["clips"][PICK][CLIPS[1]]
        results["failures"] = {PICK: {CLIPS[1]: "benchmark timeout"}}
        path.write_text(json.dumps(results), encoding="utf-8")
        result = self.run_report(folders)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{DEFAULT}: {folders[0]}/{CLIPS[0]}", result.stdout)
        self.assertIn(f"{PICK}: {folders[0]}/{CLIPS[1]} — benchmark timeout", result.stdout)
        self.assertNotIn("## 2.", result.stdout)
        result = self.run_report(folders, "--allow-missing")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"Excluded {folders[0].name} from the arms", result.stdout)

    def test_core_audit_counts_an_engine_missing_from_one_folder(self):
        folders = self.fixture()
        path = folders[0] / "results.json"
        results = json.loads(path.read_text(encoding="utf-8"))
        del results["engines"][ORACLE]
        del results["clips"][ORACLE]
        path.write_text(json.dumps(results), encoding="utf-8")
        result = self.run_report(folders)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"Unaccounted: {ORACLE}: {folders[0]}/{CLIPS[0]}", result.stdout)


if __name__ == "__main__":
    unittest.main()
