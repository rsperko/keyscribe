import argparse
import csv
import hashlib
import io
import json
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen
import wave
import zipfile


DATA = Path(__file__).resolve().parent / "data"
COUNT = 16
FREE = 20 * 1024**3
HF = "https://huggingface.co/datasets/"
VCTK = "https://datashare.ed.ac.uk/server/api/core/bitstreams/535f4286-e54c-4038-838c-a02285e32cb2/content"
L2 = HF + "chikingsley/l2-arctic-release-v5.0"
SD = "https://github.com/ffaisal93/SD-QA"
SD_RAW = "https://raw.githubusercontent.com/ffaisal93/SD-QA/c49e9ebb5adb6a0afc560d31e2248fbcc7984a9d/"
GLOBE = HF + "MushanW/GLOBE"
AFRI = HF + "intronhealth/afrispeech-200"
CLOUD = {"globe", "vctk", "sdqa"}
AFRI_STEP = f"Sign in to Hugging Face, open {AFRI}, submit the access request and accept the terms. Wait for Intron Health's approval."
SOURCES = {
    "globe": ("CC0 1.0", GLOBE, "Common Voice fallback; enhanced/resampled public parquet", "No copyright restrictions under CC0"),
    "vctk": ("CC BY 4.0", "https://datashare.ed.ac.uk/handle/10283/3443", "Upstream ZIP, HTTP ranges; mic1", "Use and adaptation with attribution when shared"),
    "sdqa": ("Apache 2.0", SD, "Upstream speaker metadata and individual test WAVs", "Use and adaptation; retain applicable notices on redistribution"),
    "l2arctic": ("CC BY-NC 4.0", L2, "Same-license v5.0 mirror, per-speaker ZIP ranges; not through the publisher's request form, no upstream checksum to verify against", "Noncommercial use; credit when shared"),
    "afrispeech": ("CC BY-NC-SA 4.0", AFRI, "Gated; approval required", "Noncommercial use; credit and share alike on adapted redistribution"),
}


def disk_budget(size):
    available = int(subprocess.check_output(["df", "-Pk", DATA], text=True).splitlines()[-1].split()[3]) * 1024
    if available - size < FREE:
        raise ValueError("Download would leave less than 20 GiB free")


def retrieve(url, limit, destination=None, interval=None):
    headers = {"Range": f"bytes={interval[0]}-{interval[1]}"} if interval else {}
    for attempt in range(3):
        disk_budget(limit)
        try:
            with urlopen(Request(url, headers=headers), timeout=35) as response:
                match = None
                if interval:
                    match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", response.headers.get("Content-Range", ""))
                    if response.status != 206 or not match or tuple(map(int, match.groups()[:2])) != interval:
                        if attempt < 2:
                            continue
                        raise ValueError(f"Archive server did not honor bytes {interval[0]}-{interval[1]} (HTTP {response.status})")
                size = int(response.headers.get("Content-Length", 0))
                if size > limit:
                    raise ValueError("Download exceeds its reserved byte limit")
                if destination is None:
                    body = response.read(limit + 1)
                    if len(body) > limit or (interval and len(body) != limit):
                        raise ValueError("Unexpected download size")
                    return (body, int(match[3])) if match else body
                with destination.open("wb") as output:
                    while chunk := response.read(1024 * 1024):
                        if output.tell() + len(chunk) > limit:
                            raise ValueError("Download exceeds its reserved byte limit")
                        output.write(chunk)
                    if size and output.tell() != size:
                        raise ValueError("Incomplete download")
                return
        except (HTTPError, URLError, TimeoutError) as error:
            if attempt == 2 or (isinstance(error, HTTPError) and error.code not in {429, 500, 502, 503, 504}):
                raise
            time.sleep(2**attempt)


class RemoteZip(io.RawIOBase):
    def __init__(self, url):
        self.url = url
        _, self.size = retrieve(url, 4, interval=(0, 3))
        self.position = 0
        self.start = 0
        self.buffer = b""
        tail = min(self.size, 128 * 1024)
        self.prefetch(self.size - tail, tail)

    def seekable(self):
        return True

    def tell(self):
        return self.position

    def seek(self, offset, whence=0):
        self.position = (0, self.position, self.size)[whence] + offset
        if self.position < 0:
            raise OSError("Seek before start of archive")
        return self.position

    def prefetch(self, start, size):
        self.start = start
        self.buffer, _ = retrieve(self.url, size, interval=(start, start + size - 1))

    def read(self, size=-1):
        remaining = max(0, self.size - self.position)
        size = remaining if size < 0 else min(remaining, size)
        if not size:
            return b""
        start = self.position - self.start
        if start < 0 or start + size > len(self.buffer):
            self.prefetch(self.position, size)
            start = 0
        self.position += size
        return self.buffer[start:start + size]


def archive_file(archive, member):
    entry = archive.getinfo(member)
    start = entry.header_offset
    archive.fp.prefetch(start, min(archive.fp.size - start, entry.compress_size + 1024))
    return archive.read(entry)


def seeded(values, salt):
    return sorted(values, key=lambda value: hashlib.sha256(f"keyscribe-accents-v1:{salt}:{value}".encode()).digest())


class Corpus:
    def __init__(self, name, folder):
        self.folder = folder
        self.name = name
        license_, source, method, _ = SOURCES[name]
        self.manifest = dict(schemaVersion=1, corpus="accents", dataset=name, license=license_,
                             source=source, method=method, speakers={}, clips=[])

    def speaker(self, speaker, group, l1, accent, gender, candidates, dialect=None):
        sid = f"{self.name}-{speaker}"
        if not re.fullmatch(r"[\w-]+", sid) or sid in self.manifest["speakers"]:
            raise ValueError("Invalid or duplicated speaker ID")
        clips = []
        for clip, text, load in candidates:
            if not text or not text.strip():
                continue
            cid = f"{sid}-{clip}"
            if not re.fullmatch(r"[\w-]+", cid):
                raise ValueError("Invalid clip ID")
            filename = cid + ".wav"
            path = self.folder / filename
            disk_budget(2 * 1024**2)
            subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", "pipe:0",
                            "-map_metadata", "-1", "-vn", "-t", "15.1", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", path],
                           input=load(), check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
            with wave.open(str(path), "rb") as wav:
                duration = wav.getnframes() / wav.getframerate()
            if not 2 <= duration <= 15:
                path.unlink()
                continue
            clips.append(dict(id=cid, file=filename, text=text.strip(), source=f"dataset:{self.name}", speaker=sid))
            if len(clips) == COUNT:
                break
        if len(clips) != COUNT:
            for clip in clips:
                (self.folder / clip["file"]).unlink()
            return False
        metadata = dict(group=group, firstLanguage=l1, accent=accent, dataset=self.name, gender=gender)
        if dialect is not None:
            metadata["dialect"] = dialect
        self.manifest["speakers"][sid] = metadata
        self.manifest["clips"].extend(clips)
        print(f"{self.name}: {group} speaker selected", file=sys.stderr, flush=True)
        return True


def l2arctic(corpus):
    base = L2 + "/resolve/cc02fd37197966e5de11ad737f7affd577c61992/"
    readme = retrieve(base + "README.original.md", 256 * 1024).decode()
    speakers = re.findall(r"^\|([A-Z]+)\|([FM])\|([A-Za-z]+)\|\d+\|\d+\|$", readme, re.M)
    if len(speakers) != 24:
        raise ValueError("Expected the published roster of 24 L2-ARCTIC speakers")
    for sid, gender, native in speakers:
        l1 = "Mandarin" if native == "Chinese" else native
        with zipfile.ZipFile(RemoteZip(base + sid + ".zip")) as archive:
            names = archive.namelist()
            audio = {Path(p).stem: p for p in names if "/wav/" in p and p.endswith(".wav")}
            text = {Path(p).stem: p for p in names if "/transcript/" in p and p.endswith(".txt")}
            def candidates():
                for key in seeded(audio.keys() & text.keys(), sid):
                    yield key.removeprefix("arctic_"), archive_file(archive, text[key]).decode(), lambda: archive_file(archive, audio[key])
            corpus.speaker(sid, l1, l1, l1 + " English", gender.lower(), candidates())


def vctk(corpus):
    groups = {accent: accent + " English" for accent in ("Scottish", "Irish", "American", "Indian")}
    groups["SouthAfrican"] = "South African English"
    groups["English"] = "England English"
    with zipfile.ZipFile(RemoteZip(VCTK)) as archive:
        roster = next(p for p in archive.namelist() if p.endswith("speaker-info.txt"))
        speakers = defaultdict(dict)
        for line in archive_file(archive, roster).decode().splitlines()[1:]:
            if match := re.match(r"\s*(p\d+)\s+\S+\s+([FM])\s+(" + "|".join(groups) + r")(?:\s|$)", line):
                sid, gender, accent = match.groups()
                speakers[accent][sid] = gender.lower()
        audio = defaultdict(dict)
        text = defaultdict(dict)
        for name in archive.namelist():
            if match := re.search(r"/(p\d+)_(\d+)_mic1\.flac$", name):
                audio[match[1]][match[2]] = name
            if match := re.search(r"/(p\d+)_(\d+)\.txt$", name):
                text[match[1]][match[2]] = name
        transcripts = [archive.getinfo(name) for rows in text.values() for name in rows.values()]
        end = max(entry.header_offset + entry.compress_size for entry in transcripts) + 1024
        archive.fp.prefetch(0, end)
        references = {entry.filename: archive.read(entry).decode() for entry in transcripts}
        for accent, group in groups.items():
            selected = 0
            for sid in seeded(speakers[accent], accent):
                def candidates():
                    keys = seeded(audio[sid].keys() & text[sid].keys(), sid)
                    def member_range(key):
                        entry = archive.getinfo(audio[sid][key])
                        start = entry.header_offset
                        end = min(archive.fp.size, start + entry.compress_size + 1024) - 1
                        body, _ = retrieve(VCTK, end - start + 1, interval=(start, end))
                        return entry, start, body
                    with ThreadPoolExecutor(max_workers=8) as pool:
                        for offset in range(0, len(keys), 8):
                            batch = keys[offset:offset + 8]
                            for key, (entry, start, body) in zip(batch, pool.map(member_range, batch), strict=True):
                                archive.fp.start, archive.fp.buffer = start, body
                                yield key, references[text[sid][key]], lambda: archive.read(entry)
                if corpus.speaker(sid, group, None, group, speakers[accent][sid], candidates()):
                    selected += 1
                    if selected == 3:
                        break


def globe(corpus):
    import pyarrow.parquet as pq

    groups = {accent: accent for accent in ("Canadian English", "Australian English", "New Zealand English",
                                             "Irish English", "Scottish English")}
    groups["United States English"] = "American English"
    speakers = defaultdict(list)
    audio = defaultdict(dict)
    base = GLOBE + "/resolve/579ae1077cac8fda90fbc880c4146f2e4dcf5f03/data/"
    for split in ("test", "val"):
        path = corpus.folder / "shard.parquet"
        retrieve(base + f"{split}-00000-of-00001.parquet", 530 * 1024**2, path)
        parquet = pq.ParquetFile(path)
        offset = 0
        for batch in parquet.iter_batches(columns=["speaker_id", "transcript", "accent", "duration", "gender"], batch_size=128):
            for i, row in enumerate(batch.to_pylist(), offset):
                if (row["accent"] in groups and row["speaker_id"] and row["transcript"] and
                        row["transcript"].strip() and row["duration"] is not None and 2 <= row["duration"] <= 15):
                    speakers[row["speaker_id"]].append((split, i, row))
            offset += batch.num_rows
        offset = 0
        wanted = {i: sid for sid, rows in speakers.items() for shard, i, _ in rows if shard == split}
        for batch in parquet.iter_batches(columns=["audio"], batch_size=64):
            for i in range(batch.num_rows):
                if sid := wanted.get(offset + i):
                    audio[sid][(split, offset + i)] = batch.column(0)[i].as_py()["bytes"]
            offset += batch.num_rows
        path.unlink()
    for accent, group in groups.items():
        selected = 0
        for sid in seeded(speakers, accent):
            rows = {f"{split}-{i}": (split, i, row) for split, i, row in speakers[sid] if row["accent"] == accent}
            if len(rows) < COUNT:
                continue
            def candidates():
                for key in seeded(rows, sid):
                    split, i, row = rows[key]
                    yield key, row["transcript"], lambda: audio[sid][(split, i)]
            gender = next(iter(rows.values()))[2]["gender"]
            if f"globe-{sid}" not in corpus.manifest["speakers"] and corpus.speaker(sid, group, None, accent, gender, candidates()):
                selected += 1
                if selected == 3:
                    break


def sdqa(corpus):
    dialects = dict(aus="Australian English", gbr="British English", ind_n="North Indian English",
                    ind_s="South Indian English", irl="Irish English", kenya="Kenyan English", nga="Nigerian English",
                    nzl="New Zealand English", phl="Philippine English", usa="American English", zaf="South African English")
    languages = dict(afr="Afrikaans", bho="Bhojpuri", eng="English", fil="Filipino", hin="Hindi", ibo="Igbo",
                     kik="Kikuyu", tam="Tamil", tcy="Tulu", tel="Telugu", yor="Yoruba", zul="Zulu")
    def metadata(split):
        body = retrieve(SD_RAW + f"asr_metadata/{split}/asr_output_with_metadata_eng.csv", 16 * 1024**2)
        return csv.DictReader(io.StringIO(body.decode()), delimiter="\t")
    dev_speakers = {row["user_id"] for row in metadata("dev")}
    speakers = defaultdict(dict)
    for row in metadata("test"):
        sid, region, path = row["user_id"], row["region"], row["audio_file"]
        if sid and sid not in dev_speakers and path.startswith(f"test/eng/{region}/wav_eng/") and row["gold"].strip():
            speakers[sid].setdefault(row["example_id"], row)
    group_counts = Counter()
    dialect_counts = Counter()
    for sid in seeded(speakers, "sdqa-test"):
        rows = speakers[sid]
        if len(rows) < COUNT:
            continue
        row = next(iter(rows.values()))
        region = row["region"]
        accent = dialects[region]
        l1 = languages.get(row["mother_tongue"])
        group = l1 if l1 and l1 != "English" else ("Indian English" if region in {"ind_n", "ind_s"} else accent)
        if group_counts[group] >= 3 or dialect_counts[region] >= 3:
            continue
        def candidates():
            for key in seeded(rows, sid):
                row = rows[key]
                yield key, row["gold"], lambda: retrieve(SD_RAW + quote(row["audio_file"]), 4 * 1024**2)
        if corpus.speaker(sid, group, l1, accent, row["gender"], candidates(), dialect=region):
            group_counts[group] += 1
            dialect_counts[region] += 1


def afrispeech(_):
    raise ValueError(AFRI_STEP)


def fetch(name, builder):
    final = DATA / name
    if (final / "manifest.json").is_file():
        print(f"{name}: already fetched")
        return
    if final.exists():
        raise ValueError(f"{final} exists without a manifest; move it before retrying")
    with tempfile.TemporaryDirectory(prefix=f".{name}-", dir=DATA) as temporary:
        folder = Path(temporary) / name
        folder.mkdir()
        corpus = Corpus(name, folder)
        builder(corpus)
        if not corpus.manifest["clips"]:
            raise ValueError("No speakers qualified")
        (folder / "manifest.json").write_text(json.dumps(corpus.manifest, ensure_ascii=False, indent=2) + "\n")
        folder.rename(final)


def ledger():
    print("| Dataset | Licence | Source URL | How fetched | Speakers | Clips | Audio minutes | Licence and local use |")
    print("|---|---|---|---|---:|---:|---:|---|")
    for name, (license_, url, method, allows) in SOURCES.items():
        folder = DATA / name
        speakers = clips = 0
        seconds = 0
        if (folder / "manifest.json").is_file():
            manifest = json.loads((folder / "manifest.json").read_text())
            speakers = len(manifest["speakers"])
            clips = len(manifest["clips"])
            for clip in manifest["clips"]:
                with wave.open(str(folder / clip["file"]), "rb") as wav:
                    seconds += wav.getnframes() / wav.getframerate()
        print(f"| {name} | {license_} | {url} | {method} | {speakers} | {clips} | {seconds / 60:.2f} | {allows}. {'Local evaluation and the cloud models in cloud.py' if name in CLOUD else 'Local evaluation only'}; never committed or shipped. |")


def main():
    parser = argparse.ArgumentParser(description="Fetch public speech for local evaluation. Requires ffmpeg.",
        epilog="Parquet usage: uv run --no-cache --with pyarrow corpus/accents/fetch.py {globe,all}")
    parser.add_argument("dataset", choices=[*SOURCES, "all", "ledger"])
    name = parser.parse_args().dataset
    if name == "ledger":
        ledger()
        return 0
    DATA.mkdir(parents=True, exist_ok=True)
    builders = dict(globe=globe, vctk=vctk, sdqa=sdqa, l2arctic=l2arctic, afrispeech=afrispeech)
    failed = False
    for dataset in SOURCES if name == "all" else (name,):
        try:
            fetch(dataset, builders[dataset])
        except (ValueError, OSError, ImportError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
            print(f"{dataset}: {error}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
