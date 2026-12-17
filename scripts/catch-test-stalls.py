#!/usr/bin/env python3
import fcntl
import os
import select
import signal
import subprocess
import sys
import termios
import threading
import time
from array import array
from datetime import datetime
from pathlib import Path


SILENCE_SECONDS = 10
LOOKUP_SECONDS = 5
SAMPLE_DIR = Path('.build/test-stalls')


def test_helper(root):
    processes = subprocess.check_output(['/bin/ps', '-axww', '-o', 'pid=,ppid=,comm='], text=True, errors='replace')
    parents = {}
    helpers = []
    for row in processes.splitlines():
        pid, parent, *name = row.split(maxsplit=2)
        parents[pid] = parent
        if name and os.path.basename(name[0]) == 'swiftpm-testing-helper':
            helpers.append(pid)
    for pid in helpers:
        ancestor = parents[pid]
        while ancestor != '0' and ancestor in parents:
            if ancestor == str(root):
                return pid
            ancestor = parents[ancestor]
    return None


def watch_stalls(command, last_output):
    sampled = None
    looked = 0
    while command.poll() is None:
        time.sleep(0.2)
        silence = last_output()
        if silence == sampled or time.monotonic() - silence <= SILENCE_SECONDS:
            continue
        if time.monotonic() - looked < LOOKUP_SECONDS:
            continue
        looked = time.monotonic()
        try:
            pid = test_helper(command.pid)
            if not pid or silence != last_output() or command.poll() is not None:
                continue
            sampled = silence
            SAMPLE_DIR.mkdir(parents=True, exist_ok=True)
            path = SAMPLE_DIR / datetime.now().strftime('%Y%m%d-%H%M%S-%f.txt')
            subprocess.run(['/usr/bin/sample', pid, '3', '-file', str(path)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
            notice = f'Test output stopped for {SILENCE_SECONDS}s; sampled the test process into {path}'
        except (OSError, subprocess.CalledProcessError) as error:
            sampled = silence
            notice = f'Could not sample stalled test output: {error}'
        os.write(sys.stderr.fileno(), (notice + '\n').encode())


def main():
    if len(sys.argv) < 2:
        sys.exit('usage: catch-test-stalls.py <command> [arguments...]')
    if sys.stdout.isatty():
        os.execvp(sys.argv[1], sys.argv[1:])
    command = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def forward(signum, _frame):
        try:
            command.send_signal(signum)
        except ProcessLookupError:
            pass

    signal.signal(signal.SIGINT, signal.SIG_IGN)
    for signum in (signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(signum, forward)

    last_output = time.monotonic()
    threading.Thread(target=watch_stalls, args=(command, lambda: last_output), daemon=True).start()
    fd = command.stdout.fileno()
    pending = b''
    while command.poll() is None:
        if not select.select([fd], [], [], 0.1)[0]:
            continue
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        last_output = time.monotonic()
        lines, newline, tail = (pending + chunk).rpartition(b'\n')
        if newline:
            sys.stdout.buffer.write(lines + newline)
            sys.stdout.buffer.flush()
        pending = tail
    remaining = array('i', [0])
    fcntl.ioctl(fd, termios.FIONREAD, remaining, True)
    sys.stdout.buffer.write(pending + command.stdout.read(remaining[0]))
    sys.stdout.buffer.flush()
    status = command.wait()
    sys.exit(128 - status if status < 0 else status)


if __name__ == '__main__':
    main()
