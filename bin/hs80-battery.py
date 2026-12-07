#!/usr/bin/python3 -I
"""Read the Corsair HS80 battery from its USB receiver or its USB cable.

UPower never sees this headset. It speaks Corsair's Bragi HID protocol on
the interface whose report descriptor uses usage page 0xFF42: through the
wireless receiver (1b1c:0a6b), or directly while it is plugged in with its
USB cable (1b1c:0a69 switched on, 1b1c:0a6a switched off and charging).
The cable is tried first, since the receiver loses the headset while it is
wired. This prints one JSON object and exits:

    {"percent": 0-100, "charging": true|false, "full": true|false, "wired": true|false}

Exit 0 with a reading, 2 when a headset node is plugged in but not readable
(run setup-battery.sh), 3 when the receiver is there but the headset is off
or out of range, 1 when there is nothing to report.
"""

import errno
import json
import os
import select
import sys
import time

sys.dont_write_bytecode = True

VID = 0x1B1C
RECEIVER = 0x0A6B
WIRED = (0x0A69, 0x0A6A)
_VID_BYTES = f"{VID:08X}".encode("ascii")
_PID_TAGS = tuple((pid == RECEIVER, pid, f"{VID:08X}:{pid:08X}".encode("ascii")) for pid in WIRED + (RECEIVER,))
USAGE_PAGE = b"\x06\x42\xff"
PKT = 64
REPORT_IN = 0x01
REPORT_NOTIFY = 0x03
GET = 0x02
PROP_LEVEL = 0x0F
PROP_STATUS = 0x10
PROP_BITMAP = 0x36
HIDRAW_ROOT = "/sys/class/hidraw"
DEV_DIR = "/dev"
# _IOR('H', 0x03, struct hidraw_devinfo) — 8-byte devinfo.
HIDIOCGRAWINFO = (2 << 30) | (8 << 16) | (ord("H") << 8) | 0x03


def candidates():
    """Yield (path, product id) for every Bragi node, cable before receiver."""
    root = HIDRAW_ROOT
    try:
        names = os.listdir(root)
    except OSError:
        return
    found = []
    for name in sorted(names):
        if not name.startswith("hidraw"):
            continue
        device = os.path.join(root, name, "device")
        try:
            with open(os.path.join(device, "uevent"), "rb") as handle:
                uevent = handle.read(4096)
        except OSError:
            continue
        if _VID_BYTES not in uevent:
            continue
        matched = None
        for is_recv, pid, tag in _PID_TAGS:
            if tag in uevent:
                matched = (is_recv, pid)
                break
        if matched is None:
            continue
        try:
            with open(os.path.join(device, "report_descriptor"), "rb") as handle:
                descriptor = handle.read(4096)
        except OSError:
            continue
        if USAGE_PAGE not in descriptor:
            continue
        found.append((matched[0], os.path.join(DEV_DIR, name), matched[1]))
    for _receiver, path, pid in sorted(found):
        yield path, pid


def identity_matches(fd, pid):
    import fcntl
    import struct

    try:
        raw = fcntl.ioctl(fd, HIDIOCGRAWINFO, b"\x00" * 8)
    except OSError:
        return False
    _bustype, vendor, product = struct.unpack("<IHH", raw)
    return vendor == VID and product == pid


def drain(fd):
    deadline = time.monotonic() + 0.05
    while time.monotonic() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.01)
        if not ready:
            return
        try:
            os.read(fd, 256)
        except BlockingIOError:
            return


def read_report(fd, timeout, report_id=None):
    deadline = time.monotonic() + timeout
    while True:
        remain = deadline - time.monotonic()
        if remain <= 0:
            return None
        ready, _, _ = select.select([fd], [], [], remain)
        if not ready:
            return None
        try:
            data = os.read(fd, 256)
        except BlockingIOError:
            continue
        if not data or data[0] == REPORT_NOTIFY:
            continue
        if report_id is None or data[0] == report_id:
            return data


def get_prop(fd, child, prop, timeout):
    packet = bytearray(PKT)
    packet[0] = 0x02
    packet[1] = 0x08 | (child & 0x07)
    packet[2] = GET
    packet[3] = prop & 0xFF
    try:
        os.write(fd, packet)
    except OSError:
        return None
    data = read_report(fd, timeout, REPORT_IN)
    if not data or len(data) < 5:
        return None
    if data[2] != GET or data[3] != 0:
        return None
    return data[4:]


def percent_of(value):
    # The level is a little-endian count of tenths of a percent.
    if not value or len(value) < 2:
        return None
    tenths = value[0] | (value[1] << 8)
    if 0 <= tenths <= 1000:
        return int(round(tenths / 10))
    return None


def children_of(bitmap_value):
    found = []
    if bitmap_value:
        bitmap = bitmap_value[0]
        for child in range(1, 8):
            if (bitmap >> child) & 1:
                found.append(child)
    if not found:
        found = [1, 0]
    return found


class HeadsetOff(Exception):
    """The receiver answered in Bragi and lists no connected headset."""


def read_bragi(fd, wired, probe):
    if wired:
        # On the cable the headset answers as the root device itself.
        children = [0]
    else:
        bitmap = get_prop(fd, 0, PROP_BITMAP, 0.4)
        if probe:
            print("bitmap", "none" if bitmap is None else bitmap[:4].hex())
        if bitmap and not bitmap[0] & 0xFE:
            # The receiver answered and lists no headset: it is off or out of
            # range. Nothing else is written to the receiver this run.
            raise HeadsetOff()
        children = children_of(bitmap)
    for child in children:
        level = get_prop(fd, child, PROP_LEVEL, 0.4)
        status = get_prop(fd, child, PROP_STATUS, 0.4) if level is not None else None
        if probe:
            print(
                "child",
                child,
                "level",
                "none" if level is None else level[:4].hex(),
                "status",
                "none" if status is None else status[:4].hex(),
            )
        pct = percent_of(level)
        if pct is None:
            continue
        # 1 charging (seen on the cable), 2 on battery (seen unplugged at
        # 89%), 3 full. Anything else counts as neither.
        code = status[0] if status else 0
        return pct, code == 1, code == 3
    return None


def read_legacy(fd, probe):
    """Older HS80 builds answer one status write with event bytes, not Bragi GET."""
    packet = bytearray(PKT)
    packet[0] = 0x02
    packet[1] = 0x08
    packet[2] = 0x09
    try:
        os.write(fd, packet)
    except OSError:
        return None
    deadline = time.monotonic() + 0.8
    pct = None
    charging = None
    while time.monotonic() < deadline and (pct is None or charging is None):
        data = read_report(fd, max(0.05, deadline - time.monotonic()), None)
        if not data:
            break
        if probe:
            print("legacy", data[:12].hex())
        if len(data) >= 7 and data[3] == PROP_LEVEL:
            raw = data[5] | (data[6] << 8)
            if 0 <= raw <= 1000:
                pct = int(round(raw / 10))
        elif len(data) >= 6 and data[3] == PROP_STATUS:
            charging = data[5] == 1
    if pct is None or not (0 <= pct <= 100):
        return None
    return pct, bool(charging), False


def read_node(path, pid, probe):
    """Return a reading, None when the node answers nothing, or raise OSError."""
    fd = os.open(path, os.O_RDWR | os.O_CLOEXEC | os.O_NONBLOCK)
    try:
        if not identity_matches(fd, pid):
            return None
        wired = pid in WIRED
        if probe:
            print("node", path, f"{pid:04x}", "cable" if wired else "receiver")
        drain(fd)
        try:
            reading = read_bragi(fd, wired, probe)
        except HeadsetOff:
            return None
        if reading is None and not wired:
            reading = read_legacy(fd, probe)
        return reading
    finally:
        os.close(fd)


def emit(pct, charging, full, wired):
    json.dump(
        {"percent": pct, "charging": bool(charging), "full": bool(full), "wired": bool(wired)},
        sys.stdout,
        separators=(",", ":"),
    )
    sys.stdout.write("\n")
    sys.stdout.flush()


def main(argv):
    probe = "--probe" in argv
    denied = False
    seen = False
    for path, pid in candidates():
        try:
            reading = read_node(path, pid, probe)
        except OSError as exc:
            if exc.errno in (errno.EACCES, errno.EPERM):
                denied = True
                if probe:
                    print("permission", path)
            continue
        seen = True
        if reading is not None:
            emit(*reading, pid in WIRED)
            return 0
    if denied:
        return 2
    if probe:
        print("no-reading" if seen else "absent")
    return 3 if seen else 1


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except BrokenPipeError:
        sys.exit(1)
    except Exception:
        if "--probe" in sys.argv:
            raise
        sys.exit(1)
