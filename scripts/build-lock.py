#!/usr/bin/env python3
import fcntl
import os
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


def run_holding_lock(command):
    child = subprocess.Popen(command)
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, lambda received, frame: child.send_signal(received))
    status = child.wait()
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


main()
