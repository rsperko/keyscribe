import os
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from sleep_note import note, sleep_since

PREFLIGHT = Path(__file__).resolve().parent / "preflight.sh"

LOG = "\n".join([
    "2026-12-22 07:40:00 -0600 Sleep               \tEntering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active",
    "2026-12-22 07:50:00 -0600 Wake                \tWake from Deep Idle [CDNVA] : due to smc.sysState.Wake",
    "2026-12-22 07:53:53 -0600 Sleep               \tEntering Sleep state due to 'Software Sleep pid=412':TCPKeepAlive=active",
    "2026-12-22 07:53:54 -0600 Wake Requests       \t[process=dasd request=SleepService deltaSecs=1070]",
    "2026-12-22 07:53:55 -0600 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to smc.sysState.Wake",
    "2026-12-22 07:55:25 -0600 Assertions          \tPID 76071(cloudd) Created SystemIsActive \"Sleep\"",
    "2026-12-22 07:56:14 -0600 Sleep               \tEntering Sleep state due to 'Maintenance Sleep':TCPKeepAlive=active",
    "2026-12-22 08:03:48 -0600 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to rtc/Maintenance",
    "2026-12-22 08:04:00 -0600 Wake                \tDarkWake to FullWake from Deep Idle [CDNVA] : due to UserActivity",
])


def at(clock):
    return datetime.strptime(f"2026-12-22 {clock} -0600", "%Y-%m-%d %H:%M:%S %z").timestamp()


class SleepNoteTests(unittest.TestCase):
    def test_counts_only_sleeps_since_the_run_started(self):
        self.assertEqual(sleep_since(LOG, at("07:52:00")), (2, 456))
        self.assertEqual(sleep_since(LOG, at("08:03:50")), (0, 0))

    def test_a_drop_to_dark_wake_is_not_a_sleep(self):
        log = ("2026-12-21 08:14:46 -0600 Sleep               \tEntering DarkWake state due to 'Clamshell Sleep'\n"
               "2026-12-21 08:15:46 -0600 Wake                \tDarkWake to FullWake from Deep Idle [CDNVA]")
        self.assertEqual(sleep_since(log, 0), (0, 0))

    def test_an_unreadable_log_counts_nothing(self):
        self.assertEqual(sleep_since("", 0), (0, 0))
        self.assertEqual(sleep_since("garbage\n2026-12-22 Sleep", 0), (0, 0))

    def test_a_failed_run_is_told_to_rerun_awake(self):
        self.assertEqual(note(6, 562, failed=True),
                         "The Mac slept during this run (6 times, about 9 min asleep); failures may be timing, "
                         "not code. Keep it plugged in with the lid open and rerun.")

    def test_a_passing_run_only_states_the_sleep(self):
        self.assertEqual(note(1, 20, failed=False),
                         "The Mac slept during this run (1 time, under 1 min asleep).")

    def test_a_run_without_sleep_says_nothing(self):
        self.assertEqual(note(0, 0, failed=True), "")


class StayAwakeTests(unittest.TestCase):
    def run_preflight(self, argument):
        with tempfile.TemporaryDirectory() as folder:
            record = Path(folder) / "arguments"
            stub = Path(folder) / "caffeinate"
            stub.write_text(f'#!/bin/sh\nwhile kill -0 "$3"; do sleep 0.05; done\necho "$@" > "{record}.partial"\nmv "{record}.partial" "{record}"\n')
            stub.chmod(0o755)
            run = subprocess.Popen([PREFLIGHT, argument], env={**os.environ, "PATH": f"{folder}:{os.environ['PATH']}"},
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                run.communicate(timeout=30)
            finally:
                run.kill()
                run.wait()
            deadline = time.monotonic() + 30
            while not record.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            arguments = record.read_text().split() if record.exists() else None
            return run.returncode, arguments, ["-i", "-w", str(run.pid)]

    def test_the_run_holds_off_idle_sleep_without_blocking_or_changing_its_exit_code(self):
        for argument, expected_status in [("--help", 0), ("--bogus", 2)]:
            with self.subTest(argument=argument):
                status, arguments, expected = self.run_preflight(argument)
                self.assertEqual(arguments, expected)
                self.assertEqual(status, expected_status)


if __name__ == "__main__":
    unittest.main()
