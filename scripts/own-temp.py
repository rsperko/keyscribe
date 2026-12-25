#!/usr/bin/env python3
import os
import re
import shutil
import signal
import subprocess
import sys
from pathlib import Path


def remove_dead_scratch(root):
    with os.scandir(root) as entries:
        for entry in entries:
            match = re.fullmatch(r"ks-suite-([1-9][0-9]{0,9})", entry.name)
            if not match:
                continue
            try:
                if not entry.is_dir(follow_symlinks=False) or entry.stat(follow_symlinks=False).st_uid != os.getuid():
                    continue
                os.kill(int(match[1]), 0)
            except (ProcessLookupError, OverflowError):
                shutil.rmtree(entry.path, ignore_errors=True)
            except (FileNotFoundError, PermissionError):
                pass


def run(command, root):
    remove_dead_scratch(root)
    scratch = root / f"ks-suite-{os.getpid()}"
    scratch.mkdir(mode=0o700)
    try:
        child = subprocess.Popen(command, env={**os.environ, "TMPDIR": str(scratch)})
        for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(signum, lambda received, _frame: child.send_signal(received))
        status = child.wait()
        try:
            leftovers = sorted(os.listdir(scratch))
        except FileNotFoundError:
            leftovers = []
        if leftovers:
            print(f"own-temp: {len(leftovers)} leftover(s) in {scratch}: " + ", ".join(map(repr, leftovers[:5])),
                  file=sys.stderr)
            if status == 0:
                return 1
        return 128 - status if status < 0 else status
    finally:
        try:
            shutil.rmtree(scratch)
        except FileNotFoundError:
            pass


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: own-temp.py <command> [arguments...]")
    sys.exit(run(sys.argv[1:], Path("/tmp")))
