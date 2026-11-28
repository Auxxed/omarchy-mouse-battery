#!/usr/bin/python3 -I
"""Read a headset's battery through HeadsetControl, when it is installed.

HeadsetControl (https://github.com/Sapd/HeadsetControl) knows the vendor
protocols of many USB and 2.4 GHz headsets (Logitech G, SteelSeries Arctis,
HyperX, Corsair, Roccat...). This runs `headsetcontrol -b -o json` with a
time limit and an output cap, takes the first headset that reports a level,
and prints one JSON object:

    {"percent": 0-100, "charging": true|false, "name": "Arctis Nova 7"}

Exit 0 with a reading, 3 when a headset answered without a level (off, or
asleep on its dongle), 1 when HeadsetControl is missing or found nothing.
The widget only asks this when the HS80 reader found no Corsair receiver,
so the two never talk to the same device.
"""

import json
import os
import re
import select
import subprocess
import sys
import time

sys.dont_write_bytecode = True

HEADSETCONTROL = "/usr/bin/headsetcontrol"
TIMEOUT = 6.0
MAX_OUTPUT = 65536
NAME_UNSAFE = re.compile("[\x00-\x1f\x7f-\x9f<>&\u200e\u200f\u202a-\u202e\u2066-\u2069]")


def run_capped(argv):
    """stdout of argv, or None past the time limit or the byte cap."""
    proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            env={"PATH": "/usr/bin", "LANG": "C.UTF-8"}, start_new_session=True)
    out = b""
    deadline = time.monotonic() + TIMEOUT
    try:
        fd = proc.stdout.fileno()
        while True:
            remain = deadline - time.monotonic()
            if remain <= 0:
                return None
            ready, _, _ = select.select([fd], [], [], remain)
            if not ready:
                continue
            chunk = os.read(fd, 8192)
            if not chunk:
                break
            out += chunk
            if len(out) > MAX_OUTPUT:
                return None
        proc.wait(max(0.1, deadline - time.monotonic()))
        return out
    except subprocess.TimeoutExpired:
        return None
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        proc.stdout.close()


def pick(payload):
    """(percent, charging, name) of the first headset with a level, "" when
    one answered without a level, or None when there is none."""
    devices = payload.get("devices") if isinstance(payload, dict) else None
    if not isinstance(devices, list):
        return None
    answered = False
    for device in devices[:8]:
        if not isinstance(device, dict):
            continue
        battery = device.get("battery")
        if not isinstance(battery, dict):
            continue
        answered = True
        status = battery.get("status")
        level = battery.get("level")
        if status not in ("BATTERY_AVAILABLE", "BATTERY_CHARGING"):
            continue
        if isinstance(level, bool) or not isinstance(level, int) or not 0 <= level <= 100:
            continue
        name = device.get("product") or device.get("device") or "Headset"
        name = NAME_UNSAFE.sub("", str(name)).strip()[:48] or "Headset"
        return level, status == "BATTERY_CHARGING", name
    return "" if answered else None


def main(argv):
    if not os.access(HEADSETCONTROL, os.X_OK):
        return 1
    out = run_capped([HEADSETCONTROL, "-b", "-o", "json"])
    if not out:
        return 1
    try:
        payload = json.loads(out.decode("utf-8", errors="replace"))
    except (ValueError, RecursionError):
        return 1
    reading = pick(payload)
    if reading is None:
        return 1
    if reading == "":
        return 3
    percent, charging, name = reading
    json.dump({"percent": percent, "charging": charging, "name": name}, sys.stdout,
              separators=(",", ":"), ensure_ascii=True)
    sys.stdout.write("\n")
    sys.stdout.flush()
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except BrokenPipeError:
        sys.exit(1)
    except Exception:
        sys.exit(1)
