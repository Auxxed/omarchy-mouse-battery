#!/usr/bin/python3 -I
"""Read the Corsair HS80 battery from its USB receiver.

UPower never sees this headset. The receiver speaks Corsair's Bragi HID
protocol on the interface whose report descriptor uses usage page 0xFF42.
This prints one JSON object and exits:

    {"percent": 0-100, "charging": true|false}

Exit 0 with a reading, 2 when the receiver is plugged in but not readable,
1 when there is nothing to report (unplugged, headset off, or no answer).
"""

import errno
import json
import os
import select
import sys
import time

VID = 0x1B1C
PID = 0x0A6B
USAGE_PAGE = b"\x06\x42\xff"
PKT = 64
REPORT_IN = 0x01
REPORT_NOTIFY = 0x03
GET = 0x02
PROP_LEVEL = 0x0F
PROP_STATUS = 0x10
PROP_BITMAP = 0x36
# _IOR('H', 0x03, struct hidraw_devinfo) — 8-byte devinfo.
HIDIOCGRAWINFO = (2 << 30) | (8 << 16) | (ord("H") << 8) | 0x03


def candidates():
    root = "/sys/class/hidraw"
    try:
        names = os.listdir(root)
    except OSError:
        return
    for name in sorted(names):
        if not name.startswith("hidraw"):
            continue
        device = os.path.join(root, name, "device")
        try:
            with open(os.path.join(device, "uevent"), "r", encoding="ascii", errors="replace") as handle:
                uevent = handle.read()
            with open(os.path.join(device, "report_descriptor"), "rb") as handle:
                descriptor = handle.read(4096)
        except OSError:
            continue
        if f"{VID:08X}" not in uevent or f"{PID:08X}" not in uevent:
            continue
        if USAGE_PAGE not in descriptor:
            continue
        yield "/dev/" + name


def identity_matches(fd):
    import fcntl
    import struct

    try:
        raw = fcntl.ioctl(fd, HIDIOCGRAWINFO, b"\x00" * 8)
    except OSError:
        return False
    _bustype, vendor, product = struct.unpack("<Ihh", raw)
    return vendor == VID and product == PID


def open_receiver():
    denied = False
    for path in candidates():
        try:
            fd = os.open(path, os.O_RDWR | os.O_CLOEXEC | os.O_NONBLOCK)
        except OSError as exc:
            if exc.errno in (errno.EACCES, errno.EPERM):
                denied = True
            continue
        if identity_matches(fd):
            return fd
        os.close(fd)
    if denied:
        raise PermissionError("hidraw")
    return None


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
    if not value:
        return None
    byte = value[0]
    if 0 <= byte <= 100 and (len(value) < 2 or value[1] == 0):
        return byte
    if len(value) >= 2:
        word = value[0] | (value[1] << 8)
        if 0 <= word <= 100:
            return word
        if 100 < word <= 1000:
            return int(round(word / 10))
    if 0 <= byte <= 100:
        return byte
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


def read_bragi(fd, probe):
    bitmap = get_prop(fd, 0, PROP_BITMAP, 0.4)
    if probe:
        print("bitmap", "none" if bitmap is None else bitmap[:4].hex())
    for child in children_of(bitmap):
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
        # 0 discharging, 1 charging, 2 full, 3 error.
        code = status[0] if status else 0
        return pct, code == 1, code == 2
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


def emit(pct, charging, full=False):
    json.dump(
        {"percent": pct, "charging": bool(charging), "full": bool(full)},
        sys.stdout,
        separators=(",", ":"),
    )
    sys.stdout.write("\n")
    sys.stdout.flush()


def main(argv):
    probe = "--probe" in argv
    fd = None
    try:
        fd = open_receiver()
    except PermissionError:
        if probe:
            print("permission")
        return 2
    if fd is None:
        if probe:
            print("absent")
        return 1
    try:
        drain(fd)
        reading = read_bragi(fd, probe)
        if reading is None:
            reading = read_legacy(fd, probe)
    finally:
        os.close(fd)
    if reading is None:
        if probe:
            print("no-reading")
        return 1
    emit(*reading)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except BrokenPipeError:
        sys.exit(1)
    except Exception:
        if "--probe" in sys.argv:
            raise
        sys.exit(1)
