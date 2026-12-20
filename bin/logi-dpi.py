#!/usr/bin/python3 -I
"""Read or set the sensor DPI of a Logitech mouse behind a Lightspeed receiver.

Talks HID++ 2.0 over the receiver's vendor hidraw node (interface 2, usage
page 0xFF00). Newer mice (PRO X 2) expose 0x2202 EXTENDED_ADJUSTABLE_DPI,
older ones 0x2201 ADJUSTABLE_DPI. While the mouse runs its onboard profiles
(0x8100) it refuses DPI writes, so a set switches it to host mode first. It
returns to its saved profile after a power cycle, or on `onboard`. Prints
one JSON object:

    logi-dpi.py            {"dpi": 1600, "min": 100, "max": 44000, "onboard": true}
    logi-dpi.py set 800    {"dpi": 800, ..., "onboard": false}
    logi-dpi.py onboard    {"dpi": 800, ..., "onboard": true}

"onboard" is null when the mouse has no onboard profiles.

Exit 0 with a reading, 2 when the receiver is plugged in but not readable,
3 when the mouse is paired but off or asleep, 1 when there is nothing to
report (no receiver, nothing paired, or no DPI feature).
"""

import errno
import json
import os
import select
import sys
import time

sys.dont_write_bytecode = True

VID = 0x046D
RECEIVERS = (0xC539, 0xC53A, 0xC53F, 0xC547, 0xC54D)
_VID_BYTES = f"0000{VID:04X}:".encode("ascii")
_RECEIVER_BYTES = tuple(f"0000{VID:04X}:0000{pid:04X}".encode("ascii") for pid in RECEIVERS)
USAGE_PAGE = b"\x06\x00\xff"
REPORT_SHORT = 0x10
REPORT_LONG = 0x11
LONG_LEN = 20
ERROR_10 = 0x8F
ERROR_20 = 0xFF
FEATURE_ROOT = 0x0000
FEATURE_DPI = 0x2201
FEATURE_XDPI = 0x2202
FEATURE_PROFILES = 0x8100
MODE_ONBOARD = 0x01
MODE_HOST = 0x02
DPI_MIN = 50
DPI_MAX = 44000
# A sleeping PRO X 2 takes up to ~1.5 s to answer the first request.
WAKE_TIMEOUT = 2.5
HIDRAW_ROOT = "/sys/class/hidraw"
DEV_DIR = "/dev"
# _IOR('H', 0x03, struct hidraw_devinfo) — 8-byte devinfo.
HIDIOCGRAWINFO = (2 << 30) | (8 << 16) | (ord("H") << 8) | 0x03

# Software ids 2-15, rotated per request. 0 marks device notifications and
# the kernel's hid-logitech-hidpp uses 1.
_swid = os.getpid() % 14 + 2


class Offline(Exception):
    """The receiver answered for the mouse: it is paired but not linked."""


def candidates():
    root = HIDRAW_ROOT
    try:
        names = os.listdir(root)
    except OSError:
        return
    for name in sorted(names):
        if not name.startswith("hidraw"):
            continue
        device = os.path.join(root, name, "device")
        try:
            with open(os.path.join(device, "uevent"), "rb") as handle:
                uevent = handle.read(4096)
        except OSError:
            continue
        if _VID_BYTES not in uevent or not any(tag in uevent for tag in _RECEIVER_BYTES):
            continue
        try:
            with open(os.path.join(device, "report_descriptor"), "rb") as handle:
                descriptor = handle.read(len(USAGE_PAGE))
        except OSError:
            continue
        if descriptor != USAGE_PAGE:
            continue
        yield name


def paired_slots(name):
    """Device slots the receiver has paired, read from the child HID nodes.

    hid-logitech-dj gives each paired device a child node whose HID_PHYS
    ends in ":<slot>". Asking an empty slot instead makes the driver
    re-enumerate the whole receiver, so only these slots are queried.
    """
    device = os.path.join(HIDRAW_ROOT, name, "device")
    slots = []
    try:
        children = os.listdir(device)
    except OSError:
        return slots
    for child in sorted(children):
        if not child.startswith(f"0003:{VID:04X}:"):
            continue
        try:
            with open(os.path.join(device, child, "uevent"), "r", encoding="ascii", errors="replace") as handle:
                uevent = handle.read(4096)
        except OSError:
            continue
        for line in uevent.splitlines():
            if not line.startswith("HID_PHYS="):
                continue
            tail = line.rsplit(":", 1)[-1]
            if tail.isdigit() and 1 <= int(tail) <= 6 and int(tail) not in slots:
                slots.append(int(tail))
    return sorted(slots)


def identity_matches(fd):
    import fcntl
    import struct

    try:
        raw = fcntl.ioctl(fd, HIDIOCGRAWINFO, b"\x00" * 8)
    except OSError:
        return False
    _bustype, vendor, product = struct.unpack("<IHH", raw)
    return vendor == VID and product in RECEIVERS


def open_receiver():
    """Return (fd, hidraw name) for the first receiver this user can open."""
    denied = False
    for name in candidates():
        try:
            fd = os.open(os.path.join(DEV_DIR, name), os.O_RDWR | os.O_CLOEXEC | os.O_NONBLOCK)
        except OSError as exc:
            if exc.errno in (errno.EACCES, errno.EPERM):
                denied = True
            continue
        if identity_matches(fd):
            return fd, name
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


def next_swid():
    global _swid
    _swid = 2 if _swid >= 0x0F else _swid + 1
    return _swid


def request(fd, index, feature, function, params=b"", timeout=1.0):
    """Send one long HID++ 2.0 request; return the reply params or None.

    Every request carries a fresh software id, so a late answer to an
    earlier request, or another reader's traffic on the same receiver, is
    never taken for this one. Raises Offline when the receiver itself
    answers that the mouse is not linked.
    """
    tag = ((function & 0x0F) << 4) | next_swid()
    packet = bytearray(LONG_LEN)
    packet[0] = REPORT_LONG
    packet[1] = index
    packet[2] = feature
    packet[3] = tag
    packet[4:4 + len(params)] = params[:LONG_LEN - 4]
    try:
        os.write(fd, packet)
    except OSError:
        return None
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
        if len(data) < 6 or data[1] != index:
            continue
        if data[0] == REPORT_SHORT and data[2] == ERROR_10 and data[3] == feature and data[4] == tag:
            raise Offline()
        if data[0] == REPORT_LONG and data[2] == ERROR_20 and data[3] == feature and data[4] == tag:
            return None
        if data[0] == REPORT_LONG and data[2] == feature and data[3] == tag:
            return bytes(data[4:LONG_LEN])


def feature_index(fd, index, feature, timeout=1.0):
    reply = request(fd, index, FEATURE_ROOT, 0, bytes([feature >> 8, feature & 0xFF]), timeout)
    if reply and reply[0] != 0:
        return reply[0]
    return None


def find_mouse(fd, slots):
    """Return (slot, feature index, extended) for the first DPI-capable device.

    The first request to each slot gets WAKE_TIMEOUT so a sleeping mouse
    has time to answer. Raises Offline when a paired slot is not linked and
    no other slot has a DPI feature.
    """
    offline = False
    for index in slots:
        try:
            feature = feature_index(fd, index, FEATURE_XDPI, WAKE_TIMEOUT)
            if feature:
                return index, feature, True
            feature = feature_index(fd, index, FEATURE_DPI)
            if feature:
                return index, feature, False
        except Offline:
            offline = True
    if offline:
        raise Offline()
    return None


def words_of(data):
    """Big-endian words up to the 0x0000 terminator; None while unterminated."""
    words = []
    for i in range(0, len(data) - 1, 2):
        word = (data[i] << 8) | data[i + 1]
        if word == 0:
            return words
        words.append(word)
    return None


def parse_spans(words):
    """Turn a DPI list into [(low, high, step)] spans.

    A word with the top three bits set is a step marker: values from the
    word before it up to the word after it go up by that step. Any other
    word is a single value, kept as (value, value, 0).
    """
    spans = []
    i = 0
    while i < len(words):
        word = words[i]
        if word >> 13 != 0b111:
            spans.append((word, word, 0))
            i += 1
            continue
        if not spans or i + 1 >= len(words):
            break
        step = word & 0x1FFF
        low = spans[-1][1]
        high = words[i + 1]
        if step and high > low and (high >> 13) != 0b111:
            if spans[-1][0] == spans[-1][1]:
                spans.pop()
            spans.append((low, high, step))
        i += 2
    return spans


def dpi_spans(fd, index, feature, extended):
    blob = bytearray()
    words = None
    if extended:
        # getDpiRanges(sensor, direction, page): 13 bytes a page, and a word
        # can straddle the page break, so pages are joined before parsing.
        for page in range(8):
            reply = request(fd, index, feature, 2, bytes([0, 0, page]))
            if not reply or reply[2] != page:
                break
            blob += reply[3:16]
            words = words_of(bytes(blob))
            if words is not None:
                break
    else:
        reply = request(fd, index, feature, 1, b"\x00")
        if reply:
            blob += reply[1:16]
        words = words_of(bytes(blob) + b"\x00\x00")
    return parse_spans(words or [])


def snap(target, spans):
    """Nearest DPI the sensor accepts; spans can have different steps."""
    best = None
    for low, high, step in spans:
        if target <= low:
            value = low
        elif target >= high:
            value = high
        elif step:
            value = min(high, low + round((target - low) / step) * step)
        else:
            value = low
        if best is None or abs(value - target) < abs(best - target):
            best = value
    return target if best is None else best


def current_dpi(fd, index, feature, extended):
    # Both features answer [sensor, dpi, default dpi, ...]. A dpi of 0 means
    # the sensor runs at its default.
    reply = request(fd, index, feature, 5 if extended else 2, b"\x00")
    if not reply or len(reply) < 5:
        return None
    dpi = (reply[1] << 8) | reply[2]
    if dpi == 0:
        dpi = (reply[3] << 8) | reply[4]
    return dpi or None


def onboard_mode(fd, index, profiles):
    """True on the mouse's own profile, False in host mode, None if unknown."""
    if not profiles:
        return None
    reply = request(fd, index, profiles, 2)
    if not reply:
        return None
    if reply[0] == MODE_ONBOARD:
        return True
    if reply[0] == MODE_HOST:
        return False
    return None


def set_mode(fd, index, profiles, mode):
    return request(fd, index, profiles, 1, bytes([mode])) is not None


def restore_onboard(fd, index, profiles):
    try:
        set_mode(fd, index, profiles, MODE_ONBOARD)
    except (Offline, OSError):
        pass


def set_dpi(fd, index, feature, extended, profiles, dpi, prev_onboard=None):
    hi, lo = dpi >> 8, dpi & 0xFF
    if not extended:
        return request(fd, index, feature, 3, bytes([0, hi, lo])) is not None
    lod = 0x02
    reply = request(fd, index, feature, 5, b"\x00")
    if reply and len(reply) >= 10:
        lod = reply[9]
    switched = False
    if profiles:
        if prev_onboard is None:
            prev_onboard = onboard_mode(fd, index, profiles)
        if prev_onboard is None:
            return False
        if prev_onboard:
            if not set_mode(fd, index, profiles, MODE_HOST):
                return False
            switched = True
    ok = False
    try:
        ok = request(fd, index, feature, 6, bytes([0, hi, lo, hi, lo, lod])) is not None
        return ok
    finally:
        if switched and not ok:
            restore_onboard(fd, index, profiles)


def emit(dpi, spans, onboard):
    low = min(span[0] for span in spans) if spans else 0
    high = max(span[1] for span in spans) if spans else 0
    json.dump(
        {"dpi": dpi, "min": low, "max": high, "onboard": onboard},
        sys.stdout,
        separators=(",", ":"),
    )
    sys.stdout.write("\n")
    sys.stdout.flush()


def main(argv):
    action = "read"
    target = None
    if len(argv) == 2 and argv[1] == "onboard":
        action = "onboard"
    elif len(argv) == 3 and argv[1] == "set":
        if not argv[2].isdigit() or len(argv[2]) > 5:
            return 1
        target = int(argv[2])
        if not DPI_MIN <= target <= DPI_MAX:
            return 1
        action = "set"
    elif len(argv) != 1:
        return 1
    try:
        opened = open_receiver()
    except PermissionError:
        return 2
    if opened is None:
        return 1
    fd, name = opened
    try:
        slots = paired_slots(name)
        if not slots:
            return 1
        drain(fd)
        found = find_mouse(fd, slots)
        if found is None:
            return 1
        index, feature, extended = found
        spans = dpi_spans(fd, index, feature, extended)
        profiles = feature_index(fd, index, FEATURE_PROFILES)
        prev_onboard = None
        if action == "set":
            if spans:
                target = snap(target, spans)
            if extended and profiles:
                prev_onboard = onboard_mode(fd, index, profiles)
                if prev_onboard is None:
                    return 3
            if not set_dpi(fd, index, feature, extended, profiles, target, prev_onboard=prev_onboard):
                return 3
        elif action == "onboard":
            if not profiles or not set_mode(fd, index, profiles, MODE_ONBOARD):
                return 3
        try:
            dpi = current_dpi(fd, index, feature, extended)
            onboard = onboard_mode(fd, index, profiles)
        except Offline:
            if action == "set" and prev_onboard:
                restore_onboard(fd, index, profiles)
            raise
        if dpi is None:
            if action == "set" and prev_onboard:
                restore_onboard(fd, index, profiles)
            return 3
    except Offline:
        return 3
    finally:
        os.close(fd)
    emit(dpi, spans, onboard)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except BrokenPipeError:
        sys.exit(1)
    except Exception:
        sys.exit(1)
