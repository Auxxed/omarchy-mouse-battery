#!/usr/bin/python3 -I
"""Read the battery of a Steam Controller (2026) from its USB cable or puck.

The controller broadcasts a battery report (input report 0x43) on its own
every few seconds. This only listens: every node is opened read-only and
nothing is ever written, so Steam's own use of the controller is untouched.
The report layout follows scbat by Gregoire Delattre (MIT):

    byte 0  report id 0x43
    byte 1  state: 1 discharging, 2 or 3 charging, 4 full
    byte 2  charge in percent

Prints one JSON object and exits:

    {"percent": 0-100, "charging": true|false, "full": true|false}

Exit 0 with a reading, 2 when a Valve node is there but not readable, 3 when
the puck or cable is there but the controller sent nothing in time (off or
asleep), 1 when there is no Steam Controller hardware at all.
"""

import errno
import json
import os
import select
import sys
import time

sys.dont_write_bytecode = True

VID = 0x28DE
PIDS = (0x1302, 0x1304)  # the controller on its cable, the wireless puck
REPORT_ID = 0x43
REPORT_LEN = 15
LISTEN_SECONDS = 4.0
MAX_NODES = 16
HIDRAW_ROOT = "/sys/class/hidraw"
DEV_DIR = "/dev"
# _IOR('H', 0x03, struct hidraw_devinfo): 8-byte devinfo.
HIDIOCGRAWINFO = (2 << 30) | (8 << 16) | (ord("H") << 8) | 0x03


def candidates():
    """hidraw names whose sysfs uevent names a Valve controller or puck."""
    try:
        names = sorted(os.listdir(HIDRAW_ROOT))
    except OSError:
        return []
    found = []
    for name in names:
        if not name.startswith("hidraw") or not name[6:].isdigit():
            continue
        try:
            with open(os.path.join(HIDRAW_ROOT, name, "device", "uevent"), "r", encoding="ascii", errors="replace") as handle:
                uevent = handle.read(4096)
        except OSError:
            continue
        if any(f"{VID:08X}:{pid:08X}" in uevent for pid in PIDS):
            found.append(name)
    return found[:MAX_NODES]


def identity_matches(fd):
    import fcntl
    import struct

    try:
        raw = fcntl.ioctl(fd, HIDIOCGRAWINFO, b"\x00" * 8)
    except OSError:
        return False
    _bustype, vendor, product = struct.unpack("<IHH", raw)
    return vendor == VID and product in PIDS


def parse(report):
    """(percent, charging, full) from a battery report, or None."""
    if len(report) < REPORT_LEN or report[0] != REPORT_ID:
        return None
    state, percent = report[1], report[2]
    if percent > 100 or state not in (1, 2, 3, 4):
        return None
    return percent, state in (2, 3, 4), state == 4


def listen(fds, seconds):
    """The first battery report any of fds sends within seconds, or None."""
    deadline = time.monotonic() + seconds
    live = list(fds)
    while live:
        remain = deadline - time.monotonic()
        if remain <= 0:
            return None
        ready, _, _ = select.select(live, [], [], remain)
        for fd in ready:
            for _ in range(64):
                try:
                    report = os.read(fd, 64)
                except BlockingIOError:
                    break
                except OSError:
                    live.remove(fd)
                    break
                if not report:
                    live.remove(fd)
                    break
                reading = parse(report)
                if reading is not None:
                    return reading
    return None


def main(argv):
    names = candidates()
    if not names:
        return 1
    fds = []
    denied = False
    try:
        for name in names:
            try:
                fd = os.open(os.path.join(DEV_DIR, name), os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
            except OSError as exc:
                if exc.errno in (errno.EACCES, errno.EPERM):
                    denied = True
                continue
            if identity_matches(fd):
                fds.append(fd)
            else:
                os.close(fd)
        if not fds:
            return 2 if denied else 1
        reading = listen(fds, LISTEN_SECONDS)
    finally:
        for fd in fds:
            os.close(fd)
    if reading is None:
        return 3
    percent, charging, full = reading
    json.dump({"percent": percent, "charging": charging, "full": full}, sys.stdout, separators=(",", ":"))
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
