import re
import subprocess
import sys
from datetime import datetime

EVENT = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d [+-]\d{4}) (Sleep(?= *\tEntering Sleep state)|DarkWake|Wake) *\t")


def sleep_since(log, start):
    count, seconds, asleep_at = 0, 0, None
    for line in log.splitlines():
        match = EVENT.match(line)
        if not match:
            continue
        at = datetime.strptime(match[1], "%Y-%m-%d %H:%M:%S %z").timestamp()
        if at < start:
            continue
        if match[2] == "Sleep":
            count += 1
            asleep_at = at
        elif asleep_at is not None:
            seconds += at - asleep_at
            asleep_at = None
    return count, seconds


def note(count, seconds, failed):
    if count == 0:
        return ""
    times = "1 time" if count == 1 else f"{count} times"
    asleep = "under 1 min" if seconds < 60 else f"about {round(seconds / 60)} min"
    text = f"The Mac slept during this run ({times}, {asleep} asleep)"
    if failed:
        return f"{text}; failures may be timing, not code. Keep it plugged in with the lid open and rerun."
    return f"{text}."


def power_log():
    try:
        run = subprocess.run(["pmset", "-g", "log"], capture_output=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return run.stdout.decode(errors="replace") if run.returncode == 0 else ""


if __name__ == "__main__":
    text = note(*sleep_since(power_log(), float(sys.argv[1])), failed="--failed" in sys.argv[2:])
    if text:
        print(text)
