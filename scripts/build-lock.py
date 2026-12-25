#!/usr/bin/env python3
import fcntl
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

HELD = "KEYSCRIBE_BUILD_LOCK_HELD"
ROOT = Path(__file__).resolve().parent.parent
HEARTBEAT = 60


def jobs():
    configured = os.environ.get("KEYSCRIBE_JOBS", "")
    if configured:
        if not configured.isdigit() or int(configured) < 1:
            sys.exit(f"!! KEYSCRIBE_JOBS must be a positive whole number (got '{configured}')")
        return configured
    cores = int(subprocess.run(["sysctl", "-n", "hw.ncpu"], capture_output=True, text=True, check=True).stdout)
    return str(max(1, cores // 2))


def lock_path():
    common = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                            capture_output=True, text=True)
    directory = Path(common.stdout.strip()) if common.returncode == 0 else ROOT / ".build"
    directory.mkdir(parents=True, exist_ok=True)
    return directory / "keyscribe-build.lock"


def try_lock(fd):
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except BlockingIOError:
        return False


def holder(fd):
    return os.pread(fd, 4096, 0).decode(errors="replace").strip() or "holder unknown"


def say(line):
    print(line, file=sys.stderr, flush=True)


def acquire(path, limit):
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o644)
    if not try_lock(fd):
        started = time.monotonic()
        say(f"Waiting for the whole test run lock: another KeyScribe build holds it ({holder(fd)}), lock {path}")
        beat = started + HEARTBEAT
        while not try_lock(fd):
            now = time.monotonic()
            if now - started >= limit:
                say(f"!! gave up after {int(limit)}s waiting for another KeyScribe build ({holder(fd)}); "
                    f"KEYSCRIBE_BUILD_LOCK_TIMEOUT raises the wait")
                sys.exit(75)
            if now >= beat:
                say(f"Waiting for the whole test run lock: still held by another KeyScribe build ({holder(fd)}), "
                    f"{int(now - started)}s so far")
                beat += HEARTBEAT
            time.sleep(1)
        say(f"got the KeyScribe build lock after {int(time.monotonic() - started)}s")
    os.ftruncate(fd, 0)
    os.pwrite(fd, f"pid {os.getpid()}, {ROOT}\n".encode(), 0)


def swift_idle():
    result = subprocess.check_output(["ps", "-axo", "comm="], text=True, timeout=2)
    tools = {"swift-build", "swift-test", "swift-package", "swift-run", "swift-driver", "swift-frontend", "swiftc",
             "xcodebuild"}
    return not any(os.path.basename(line.strip()) in tools for line in result.splitlines())


def birthtime(entry):
    return entry.stat(follow_symlinks=False).st_birthtime


def live_scratch(name):
    match = re.fullmatch(r"ks-(?:tests|suite)-([1-9][0-9]{0,9})", name)
    if not match:
        return False
    try:
        os.kill(int(match[1]), 0)
    except (ProcessLookupError, OverflowError):
        return False
    except PermissionError:
        pass
    return True


def remove_empty_driver_folder(path):
    marker = path / ".keep-directory"
    if os.listdir(path) == [marker.name] and marker.is_file() and not marker.is_symlink():
        marker.unlink()
        path.rmdir()


def clean_driver_folders_and_find_leftovers(root, started, ended, remove_driver_folders=False):
    with os.scandir(root) as entries:
        for entry in entries:
            name = entry.name
            driver_folder = remove_driver_folders and name.startswith("TemporaryDirectory.") and len(name) == 25
            looks_ours = name.startswith(("ks-", "keyscribe", "KeyScribeTest")) or (
                len(name) == 36 and re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", name, re.I))
            if not (driver_folder or looks_ours):
                continue
            try:
                if not started <= birthtime(entry) <= ended:
                    continue
                if driver_folder and entry.is_dir(follow_symlinks=False):
                    remove_empty_driver_folder(Path(entry.path))
                if looks_ours and not (name.startswith(("ks-tests-", "ks-suite-"))
                                       and entry.is_dir(follow_symlinks=False) and live_scratch(name)):
                    yield name
            except OSError:
                continue


def report_scratch(started, ended):
    try:
        root = subprocess.check_output(["getconf", "DARWIN_USER_TEMP_DIR"], text=True, timeout=2).strip()
    except (OSError, subprocess.SubprocessError):
        root = None
    try:
        remove_driver_folders = bool(root) and swift_idle()
    except (OSError, subprocess.SubprocessError):
        remove_driver_folders = False
    count = 0
    first = []
    for folder in dict.fromkeys(filter(None, (root, "/tmp"))):
        try:
            for name in clean_driver_folders_and_find_leftovers(folder, started, ended, remove_driver_folders and folder == root):
                count += 1
                if len(first) < 5:
                    first.append(repr(name))
        except OSError:
            continue
    if count:
        say(f"build-lock: {count} possible KeyScribe temp leftover(s): " + ", ".join(first))


def run_holding_lock(command):
    started = time.time()
    child = subprocess.Popen(command)
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, lambda received, frame: child.send_signal(received))
    status = child.wait()
    try:
        report_scratch(started, time.time())
    except Exception:
        pass
    sys.exit(128 - status if status < 0 else status)


def main():
    command = sys.argv[1:]
    if command == ["--jobs"]:
        print(jobs())
        return
    if not command:
        sys.exit("usage: build-lock.py --jobs | <command> [arguments...]")
    os.environ["KEYSCRIBE_JOBS"] = jobs()
    if os.environ.get(HELD):
        os.execvp(command[0], command)
    acquire(lock_path(), float(os.environ.get("KEYSCRIBE_BUILD_LOCK_TIMEOUT", "1800")))
    os.environ[HELD] = "1"
    run_holding_lock(command)


if __name__ == "__main__":
    main()
