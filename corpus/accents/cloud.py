"""Measure cloud speech models on public accent datasets (outside the app)."""
import argparse
import base64
import hashlib
import http.client as http
import io
import json
import math
import random
import socket
import subprocess
import threading
import time
import uuid
import wave
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from statistics import median, quantiles

from tournament import WER, accuracy, available_mean, number, pct, show_audit, table, wer

DATA = Path(__file__).resolve().parent / "data"
PUBLIC = {"globe", "vctk", "sdqa"}
LOCAL = ("cohere-transcribe-2", "parakeet-ultra")
RATE = 16000
SILENCE = {f"silence-{s}s": (s, 0) for s in (1, 2, 3, 5, 7)} | {
    f"noise-{s}s-{amp}": (s, amp) for s, amp in ((3, .01), (3, .02), (3, .05), (6, .02))}
PRICE_DATE = "2026-12-18"
PRICES = {"openai:gpt-transcribe": (0, 0), "openai:gpt-4o-transcribe": (6, 10),
          "openai:gpt-4o-mini-transcribe": (3, 5), "gemini:gemini-3.8-flash": (.75, 3.75),
          "gemini:gemini-4-carbon": (4, 20), "gemini:gemini-transcribe-1": (1.25, 7.50)}
PROMPT = ("Transcribe the speech in this audio verbatim, in the language spoken. Reply with the transcript only: "
          "no commentary, labels, timestamps or quotation marks. If there is no speech, reply with nothing.")

def load(path):
    return json.loads(path.read_text(encoding="utf-8"))

def guarded(folders, root):
    manifests = {}
    for folder in dict.fromkeys(path.resolve() for path in folders):
        name = folder.name
        if folder.parent != root.resolve() or name not in PUBLIC:
            raise ValueError(f"{folder}: not an approved public dataset folder")
        manifest = load(folder / "manifest.json")
        if manifest.get("dataset") != name:
            raise ValueError(f"{folder}: manifest dataset mismatch")
        seen = set()
        for clip in manifest["clips"]:
            cid, path = clip["id"], folder / clip["file"]
            speaker = manifest["speakers"].get(clip.get("speaker"), {})
            if (clip.get("source") != f"dataset:{name}" or speaker.get("dataset") != name
                    or path.parent != folder or path.resolve().parent != folder or path.is_symlink() or cid in seen):
                raise ValueError(f"{folder}/{cid}: invalid clip source, speaker, filename or duplicate ID")
            seen.add(cid)
        manifests[name] = folder, manifest
    return manifests

def wav_bytes(frames):
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        wav.writeframes(frames)
    return buffer.getvalue()

def clip_sets(manifests):
    sets = {}
    for name, (folder, manifest) in manifests.items():
        sets[name], slices = {}, defaultdict(bytearray)
        for clip in manifest["clips"]:
            path, cid = folder / clip["file"], clip["id"]
            with wave.open(str(path), "rb") as wav:
                if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, RATE):
                    raise ValueError(f"{folder}/{cid}: expected mono 16 kHz PCM16")
                sets[name][cid] = (path, wav.getnframes() / RATE, clip.get("spoken", clip["text"]))
                if name == "sdqa":
                    frames = slices[clip["speaker"]]
                    frames.extend(wav.readframes(10 * RATE - len(frames) // 2))
        if name == "sdqa":
            sets["latency"] = {}
            for speaker in manifest["speakers"]:
                if len(slices[speaker]) != 20 * RATE:
                    raise ValueError(f"{folder}/{speaker}: less than 10 seconds for latency")
                sets["latency"][speaker] = (wav_bytes(slices[speaker]), 10, None)
    rng = random.Random(0)
    sets["silence"] = {cid: (wav_bytes(bytes(2 * RATE * s) if not amp else b"".join(
        int(rng.uniform(-amp, amp) * 32767).to_bytes(2, "little", signed=True) for _ in range(s * RATE))), s, None)
        for cid, (s, amp) in SILENCE.items()}
    return sets

def cost(model, seconds, response=None):
    provider, name = model.split(":")
    usage = (response or {}).get("usage" if provider == "openai" else "usageMetadata") or {}
    if name == "gpt-transcribe":
        duration = usage.get("seconds") if usage.get("type") == "duration" else None
        return (seconds if duration is None else duration) * .0045 / 60, duration is None
    if provider == "openai":
        incoming = (usage.get("input_token_details") or {}).get("audio_tokens", usage.get("input_tokens"))
        outgoing = usage.get("output_tokens")
    elif name == "gemini-transcribe-1":
        usage = (response or {}).get("usage") or {}
        incoming = usage.get("total_input_tokens")
        outgoing = usage.get("total_output_tokens", 0) + usage.get("total_thought_tokens", 0) if incoming is not None else None
    else:
        incoming = usage.get("promptTokenCount")
        outgoing = usage.get("candidatesTokenCount", 0) + usage.get("thoughtsTokenCount", 0) if incoming is not None else None
    estimated = incoming is None or outgoing is None
    if estimated:
        incoming = seconds * (15 if provider == "openai" else 32) if incoming is None else incoming
        outgoing = (100 if provider == "gemini" and name != "gemini-transcribe-1" else 50) if outgoing is None else outgoing
    a, b = PRICES[model]
    return (a * incoming + b * outgoing) / 1e6, estimated

def read_key(service, account):
    result = subprocess.run(["security", "find-generic-password", "-w", "-s", service, "-a", account], capture_output=True)
    if result.returncode or not result.stdout.strip():
        raise ValueError("Could not read the selected provider key from Keychain")
    return result.stdout.decode().rstrip("\r\n")

def interaction_text(response):
    def texts(item):
        if isinstance(item, list):
            return [text for value in item for text in texts(value)]
        if isinstance(item, dict):
            if item.get("type") == "text" and isinstance(item.get("text"), str):
                return [item["text"]]
            return texts(item.get("content", []))
        return []
    return response.get("output_text") or "".join((texts(response.get("outputs")) or texts(response.get("steps"))))

def request(model, key, audio):
    provider, name = model.split(":")
    if provider == "openai":
        boundary = uuid.uuid4().hex
        fields = b"".join(f'--{boundary}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode()
                          for k, v in (("model", name), ("response_format", "json")))
        file = f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="clip.wav"\r\nContent-Type: audio/wav\r\n\r\n'
        return ("api.openai.com", "/v1/audio/transcriptions",
                {"Authorization": f"Bearer {key}", "Content-Type": f"multipart/form-data; boundary={boundary}"},
                fields + file.encode() + audio + f"\r\n--{boundary}--\r\n".encode())
    inline = dict(mime_type="audio/wav", data=base64.b64encode(audio).decode("ascii"))
    if name == "gemini-transcribe-1":
        path, body = "/v1beta/interactions", dict(model=name, input=[dict(type="audio", **inline)], store=False)
    else:
        path = f"/v1beta/models/{name}:generateContent"
        body = dict(contents=[dict(parts=[dict(text=PROMPT), dict(inline_data=inline)])],
                    generationConfig=dict(thinkingConfig=dict(thinkingLevel="low")))
    return "generativelanguage.googleapis.com", path, {"x-goog-api-key": key, "Content-Type": "application/json"}, json.dumps(body).encode()


connections = threading.local()

def send(host, path, headers, body):
    pool = connections.__dict__
    if host not in pool:
        pool[host] = http.HTTPSConnection(host, timeout=60)
    conn = pool[host]
    try:
        if conn.sock is None:
            conn.connect()
        start = time.perf_counter()
        conn.request("POST", path, body, headers)
        reply = conn.getresponse()
        payload = reply.read()
        wall = time.perf_counter() - start
    except (OSError, http.HTTPException):
        conn.close()
        raise
    return reply.status, json.loads(payload) if 200 <= reply.status < 300 else {}, wall

def transcript(model, response):
    if model.startswith("openai:"):
        return response["text"]
    if model == "gemini:gemini-transcribe-1":
        if response.get("status") != "completed":
            raise ValueError("Incomplete interaction")
        return interaction_text(response)
    candidate = (response.get("candidates") or [{}])[0]
    if candidate.get("finishReason") not in (None, "STOP", "FINISH_REASON_UNSPECIFIED") or response.get("promptFeedback", {}).get("blockReason"):
        raise ValueError("Abnormal finish")
    return "".join(part.get("text", "") for part in candidate.get("content", {}).get("parts", []) if not part.get("thought")).strip()

def scorer(root):
    repo = DATA.parents[2]
    sources = [Path(__file__).with_name("score.swift"), *(repo / "Sources/KeyScribeKit" / name for name in ("BenchmarkScoring.swift", "SpokenNumber.swift"))]
    digest = hashlib.sha256(b"".join(path.read_bytes() for path in sources)).hexdigest()
    binary = root / "cloud" / f"score-{digest}"
    binary.parent.mkdir(parents=True, exist_ok=True)
    if not binary.exists():
        subprocess.run([repo / "scripts/build-lock.py", "swiftc", "-O", *sources, "-o", binary], check=True)
    return lambda pairs: [json.loads(line) for line in subprocess.run([binary], check=True, text=True, capture_output=True,
        input="".join(json.dumps(dict(reference=r, hypothesis=h)) + "\n" for r, h in pairs)).stdout.splitlines()]

def costs(results):
    amounts = {model: sum(row.get("cost", 0) for rows in entry["sets"].values() for row in rows.values()) for model, entry in results.items()}
    for model, amount in amounts.items():
        estimated = any(row.get("cost_estimated") for rows in results[model]["sets"].values() for row in rows.values())
        print(f"{model}: ${amount:.5f}" + (" (includes estimates)" if estimated else ""))
    print(f"Total cost: ${sum(amounts.values()):.5f}")
    return amounts

def run(folders, models, out, budget, yes, retry_failed=False, *, root=DATA, transport=send,
        key_reader=None, score=None, pause=time.sleep):
    sets = clip_sets(guarded(folders, root))
    results = load(out) if out.exists() else {}
    def pending(model, name, cid):
        row = results.get(model, {}).get("sets", {}).get(name, {}).get(cid)
        return row is None or (retry_failed and "failure" in row)
    total = sum(row.get("cost", 0) for entry in results.values() for rows in entry["sets"].values() for row in rows.values())
    spent = total
    print(f"Estimated new requests (prices dated {PRICE_DATE}; ${spent:.5f} already recorded):")
    for model in models:
        for name, clips in sets.items():
            seconds = [sec for cid, (_, sec, _) in clips.items() if pending(model, name, cid)]
            estimate = sum(cost(model, sec)[0] for sec in seconds)
            total += estimate
            print(f"{model} {name}: {len(seconds)} clips, {sum(seconds)/60:.2f} min, ${estimate:.5f}")
    print(f"Estimated total: ${total:.5f} (budget ${budget:.5f})")
    if not yes or total > budget:
        print("No requests sent: requires --yes and an estimate within budget.")
        return
    score = score or scorer(root)
    keys = {provider: key_reader(provider) for provider in dict.fromkeys(m.split(":")[0] for m in models
            if any(pending(m, n, c) for n, clips in sets.items() for c in clips))}
    lock, reserved, stopped = threading.Lock(), 0, False
    out.parent.mkdir(parents=True, exist_ok=True)
    def save():
        temp = out.with_name(f".{out.name}.{uuid.uuid4().hex}")
        temp.write_text(json.dumps(results, ensure_ascii=False) + "\n", encoding="utf-8")
        temp.replace(out)
    batches = []
    for model in models:
        entry = results.setdefault(model, {"sets": {}})
        for name, clips in sets.items():
            rows = entry["sets"].setdefault(name, {})
            def measure(cid):
                nonlocal spent, reserved, stopped
                audio, seconds, _ = clips[cid]
                estimate, _ = cost(model, seconds)
                row, version = dict(audio_seconds=seconds, cost=0, cost_estimated=False), None
                for attempt in range(2):
                    with lock:
                        if stopped or spent + reserved + estimate > budget:
                            stopped, row["failure"] = True, "budget"
                            break
                        reserved += estimate
                    transient = False
                    try:
                        key = keys[model.split(":")[0]]
                        status, response, wall = transport(*request(model, key, audio.read_bytes() if isinstance(audio, Path) else audio))
                        if 200 <= status < 300:
                            row["cost"], row["cost_estimated"] = cost(model, seconds, response)
                            row.update(transcript=transcript(model, response).replace(key, "[redacted]"), wall_seconds=wall, retried=attempt > 0)
                            version = response.get("modelVersion")
                            row.pop("failure", None)
                        else:
                            row["failure"] = f"HTTP {status}"
                            transient = status in (429, 500, 502, 503, 504)
                    except Exception as error:
                        row["failure"] = type(error).__name__
                        transient = isinstance(error, (ConnectionError, TimeoutError, socket.gaierror, http.IncompleteRead))
                    finally:
                        with lock:
                            spent += row["cost"]
                            reserved -= estimate
                    if not transient or attempt:
                        break
                    pause(2)
                with lock:
                    old = rows.get(cid, {})
                    row["cost"] += old.get("cost", 0)
                    row["cost_estimated"] |= old.get("cost_estimated", False)
                    rows[cid] = row
                    if isinstance(version, str):
                        entry["model_version"] = version.replace(key, "[redacted]")
                    save()
            todo = [cid for cid in clips if pending(model, name, cid)]
            with ThreadPoolExecutor(max_workers=4 if name in PUBLIC else 1) as pool:
                list(pool.map(measure, todo))
        batches.extend((row, clips[cid][2]) for name, clips in sets.items() if name in PUBLIC
                       for cid, row in entry["sets"][name].items() if cid in clips and "transcript" in row and WER not in row)
    if batches:
        for (row, _), counts in zip(batches, score([(ref, row["transcript"]) for row, ref in batches]), strict=True):
            row.update(counts)
        save()
    costs(results)

def latency(rows):
    walls = [row['wall_seconds'] for row in rows if 'wall_seconds' in row and 'failure' not in row]
    return [median(walls), quantiles(walls, n=10, method='inclusive')[8] if len(walls) > 1 else walls[0]] if walls else [None, None]

def report(args):
    manifests = guarded(args.folders, DATA)
    results = load(args.out)
    sets = {name: [clip['id'] for clip in m['clips']] for name, (_, m) in manifests.items()}
    sets['silence'] = SILENCE
    if 'sdqa' in manifests:
        sets['latency'] = manifests['sdqa'][1]['speakers']
    scores, audit, rankings, paired = {}, {}, {}, defaultdict(dict)
    for name, clips in sets.items():
        rows = {model: entry['sets'].get(name, {}) for model, entry in results.items()}
        if name in PUBLIC:
            path = manifests[name][0] / 'results.json'
            local = load(path) if path.exists() else {}
            for model in LOCAL:
                rows[model] = {**local.get('clips', {}).get(model, {}), **{
                    cid: {'failure': reason} for cid, reason in local.get('failures', {}).get(model, {}).items()}}
        scores[name] = {}
        for model, recorded in rows.items():
            good = scores[name][model] = {c: recorded[c] for c in clips if c in recorded and 'failure' not in recorded[c]
                                          and (recorded[c].get(WER) is not None if name in PUBLIC else 'transcript' in recorded[c])}
            failures = [{'folder': name, 'clip': c, 'reason': recorded[c]['failure']} for c in clips if 'failure' in recorded.get(c, {})]
            missing = [{'folder': name, 'clip': c} for c in clips if c not in good and 'failure' not in recorded.get(c, {})]
            audit[f'{model} ({name})'] = dict(scored=len(good), failed=failures, unaccounted=missing)
        if name not in PUBLIC:
            continue
        manifest = manifests[name][1]
        speakers = defaultdict(set)
        for clip in manifest['clips']:
            speakers[clip['speaker']].add(clip['id'])
        second = {s for s, m in manifest['speakers'].items() if m.get('firstLanguage') and m['firstLanguage'].casefold() != 'english'}
        common = set.intersection(*(set(good) for good in scores[name].values() if good))
        groups = {name: set(speakers)}
        if name == 'sdqa':
            groups.update({'sdqa second-language speakers': second, 'sdqa other speakers': speakers.keys() - second})
        for label, members in groups.items():
            keys = [sorted(speakers[s] & common) for s in sorted(members)]
            rankings[label] = [[model, available_mean(wer([good[c] for c in ids]) for ids in keys),
                                sum(map(len, keys)), *latency(good[c] for ids in keys for c in ids)] for model, good in scores[name].items() if good]
        if name == 'sdqa':
            for model in results:
                for base in LOCAL:
                    cloud, baseline = scores[name][model], scores[name][base]
                    values = [(wer([baseline[c] for c in ids]), wer([cloud[c] for c in ids])) for s in sorted(second)
                              for ids in [sorted(speakers[s] & cloud.keys() & baseline.keys())]]
                    paired[model][base] = accuracy([a - b for a, b in values if a is not None and b is not None])
    show_audit(audit)
    for label, rows in rankings.items():
        print(f'\n{label}')
        table(['Engine', 'Speaker-mean WER', 'Clips', 'p50 s', 'p90 s'], [[m, pct(w), n, number(p50), number(p90)] for m, w, n, p50, p90 in rows])
    verdicts = {}
    for model in results:
        p50, p90 = latency(scores.get('latency', {}).get(model, {}).values())
        silence = {c: r['transcript'] for c, r in scores['silence'][model].items() if r['transcript'].strip()}
        audits = [audit[f'{model} ({name})'] for name in sets]
        failure_rate = sum(len(a['failed']) for a in audits) / sum(map(len, sets.values()))
        bar = paired[model].get(LOCAL[0], accuracy([]))
        failed = [label for label, passed in [('improvement', (bar['improvement_points'] or 0) >= 1),
                  ('bootstrap lower bound', (bar['bootstrap_95_points'] or [0])[0] > 0), ('latency', p90 is not None and p90 <= 3 and not audit[f'{model} (latency)']['failed']
                   and not any(r.get('retried') for r in results[model]['sets'].get('latency', {}).values())),
                  ('silence', not silence and len(scores['silence'][model]) == len(sets['silence'])), ('failure rate', failure_rate < .01),
                  ('coverage', not any(a['unaccounted'] for a in audits))] if not passed]
        verdicts[model] = dict(verdict='FAIL' if failed else 'PASS', failed=failed, paired=paired[model],
                               latency=[p50, p90], invented=silence, failure_rate=failure_rate, model_version=results[model].get('model_version'))
        print(f"\n{model}: {verdicts[model]['verdict']} {', '.join(failed)}; latency {number(p50)}/{number(p90)} s; failed {pct(failure_rate)}")
        for base, result in paired[model].items():
            print(f"  vs {base}: {number(result['improvement_points'])} points; 95% CI {result['bootstrap_95_points']}")
        for cid, text in silence.items():
            print(f'{cid}: {text}')
    amounts = costs(results)
    if args.json:
        args.json.write_text(json.dumps(dict(audit=audit, rankings=rankings, verdicts=verdicts, costs=amounts, total_cost=sum(amounts.values())), default=float, indent=2) + '\n')
    return int(not args.allow_missing and any(a['unaccounted'] for a in audit.values()))

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    run_args, report_args = (commands.add_parser(name) for name in ('run', 'report'))
    for command in (run_args, report_args):
        command.add_argument('folders', type=Path, nargs='+')
        command.add_argument('--out', type=Path, default=DATA / 'cloud/results.json')
    run_args.add_argument('--models', required=True)
    run_args.add_argument('--budget', type=float, default=10)
    for flag in ('yes', 'retry-failed'):
        run_args.add_argument(f'--{flag}', action='store_true')
    for provider, service in [('openai', 'com.keyscribe.llm'), ('gemini', 'com.keyscribe.dev.llm')]:
        run_args.add_argument(f'--{provider}-service', default=service)
        run_args.add_argument(f'--{provider}-account', default=f'keyscribe.llm.{provider}')
    report_args.add_argument('--json', type=Path)
    report_args.add_argument('--allow-missing', action='store_true')
    args = parser.parse_args()
    try:
        if args.command == 'report':
            return report(args)
        models = list(dict.fromkeys(args.models.split(',')))
        if set(models) - PRICES.keys() or not math.isfinite(args.budget) or args.budget < 0:
            parser.error('Use known model IDs and a finite, nonnegative budget')
        run(args.folders, models, args.out, args.budget, args.yes, args.retry_failed,
            key_reader=lambda p: read_key(getattr(args, f'{p}_service'), getattr(args, f'{p}_account')))
    except (OSError, ValueError, KeyError, wave.Error, subprocess.SubprocessError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    raise SystemExit(main())
