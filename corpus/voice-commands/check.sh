#!/usr/bin/env bash
# Usage: bash corpus/voice-commands/check.sh [--engines ids] [--dir <clip folder>] [--typed-only]
set -euo pipefail

python3 - "$(cd "$(dirname "$0")" && pwd)" "$@" <<'PY'
import argparse
import collections
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata

kit = Path(sys.argv[1])
parser = argparse.ArgumentParser(description="Check speech against the Voice Commands preview.")
parser.add_argument("--engines", default="parakeet-ultra", help="comma-separated benchmark engine ids")
parser.add_argument("--dir", type=Path, default=kit, help="folder with manifest.json and WAVs")
parser.add_argument("--typed-only", action="store_true", help="check manifest phrases without audio")
args = parser.parse_args(sys.argv[2:])
engines = args.engines.split(",")
if len(set(engines)) != len(engines) or not all(re.fullmatch(r"[a-z0-9][a-z0-9@._-]*", e) for e in engines):
    parser.error("--engines must be a comma-separated list of distinct engine ids")

binary = Path(os.environ.get("KEYSCRIBE_BIN", kit.parents[1] / "KeyScribeDev.app/Contents/MacOS/KeyScribe")).resolve()
if not os.access(binary, os.X_OK):
    parser.error(f"no executable at {binary}; set KEYSCRIBE_BIN to a built KeyScribe CLI")


def clips(folder):
    with (folder / "manifest.json").open(encoding="utf-8") as f:
        manifest = json.load(f)
    if manifest.get("schemaVersion") != 1 or manifest.get("corpus") != "voice-commands":
        raise ValueError("expected a schemaVersion 1 voice-commands manifest")
    return manifest["clips"]


def normalized(text):
    spaced = "".join(" " if unicodedata.category(c).startswith("P") else c for c in text)
    return " ".join(spaced.casefold().split())


def preview(cli, text, expect):
    result = subprocess.run([*cli, "--voice-command", text], stdout=subprocess.PIPE, text=True, timeout=30)
    lines = [line.removeprefix("resolution: ") for line in result.stdout.splitlines() if line.startswith("resolution: ")]
    if len(lines) != 1:
        return False, f"missing or duplicate resolution (exit {result.returncode})"
    no_action = expect in {"not a command", "Cancelled. Nothing ran.", "shows what you can say; runs nothing"}
    passed = result.returncode == int(no_action) and expect in lines[0]
    return passed, lines[0] if passed else f"{lines[0]} (expected {expect!r}; exit {result.returncode})"


def row(*values):
    print(*values, sep="\t", flush=True)


def check():
    reference = {c["id"]: c for c in clips(kit)}
    folder = args.dir.resolve()
    selected = clips(folder)
    ids = [c["id"] for c in selected]
    if not ids or len(set(ids)) != len(ids):
        raise ValueError("the manifest must contain nonempty, distinct clip ids")
    for clip in selected:
        original = reference.get(clip["id"])
        if not original or any(clip.get(k) != original[k] for k in ("text", "checks")):
            raise ValueError(f"{clip['id']}: not a reviewed phrase and expectation from the kit manifest")

    with tempfile.TemporaryDirectory(prefix="keyscribe-voice-commands-") as scratch:
        config = Path(scratch) / "config"
        shutil.copytree(kit / "fixture", config)
        cli = [str(binary), "--config-dir", str(config)]
        row("ENGINE", "ID", "HEARD", "RESOLUTION", "RESULT")
        typed_passes = 0
        for clip in selected:
            text = clip["text"]
            passed, resolution = preview(cli, text, clip["checks"]["voiceCommand"]["expect"])
            typed_passes += passed
            row("typed", clip["id"], text, resolution, "PASS" if passed else "FAIL")
        print(f"Typed: {typed_passes}/{len(selected)} passed", flush=True)
        if typed_passes != len(selected):
            print("Typed preview failed; check the manifest, fixture and app availability before testing audio.", file=sys.stderr)
            return 1
        if args.typed_only:
            return 0

        benchmark = subprocess.run(
            [*cli, "--benchmark", str(folder), "--raw", "--engines", args.engines],
            stdout=subprocess.PIPE, text=True, timeout=600,
        )
        transcripts = collections.defaultdict(list)
        for line in benchmark.stdout.splitlines():
            if line.startswith("RAW\t"):
                _, engine, clip_id, heard = line.split("\t", 3)
                transcripts[engine, clip_id].append(heard)
        counts = collections.defaultdict(lambda: [0, 0])
        failed = benchmark.returncode != 0
        if failed:
            print(f"Benchmark exited {benchmark.returncode}", file=sys.stderr)
        for engine in engines:
            for clip in selected:
                clip_id = clip["id"]
                rows = transcripts[engine, clip_id]
                heard = rows[0] if len(rows) == 1 else ""
                passed = False
                if len(rows) != 1:
                    resolution = "not previewed: missing or duplicate benchmark row"
                elif heard.startswith("<error:"):
                    resolution = "not previewed: benchmark error"
                elif normalized(heard) != normalized(clip["text"]):
                    resolution = "not previewed: misheard"
                else:
                    passed, resolution = preview(cli, heard, clip["checks"]["voiceCommand"]["expect"])
                row(engine, clip_id, heard, resolution, "PASS" if passed else "FAIL")
                counts[engine, clip["source"]][0] += passed
                counts[engine, clip["source"]][1] += 1
                failed |= not passed
        for (engine, source), (passed, total) in counts.items():
            print(f"{engine} / {source}: {passed}/{total} passed ({total - passed} failed)")
        return int(failed)


try:
    sys.exit(check())
except (KeyError, ValueError, OSError, subprocess.TimeoutExpired) as exc:
    print(f"Voice Commands check: {exc}", file=sys.stderr)
    sys.exit(1)
PY
