import sys
import unittest
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from sleep_note import note, sleep_since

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


if __name__ == "__main__":
    unittest.main()
