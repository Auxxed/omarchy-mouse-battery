#!/usr/bin/python3 -I
"""Read or set the sensor DPI of a Logitech mouse behind a Lightspeed receiver.

Talks HID++ 2.0 over the receiver's vendor hidraw node (interface 2, usage
page 0xFF00). Newer mice (PRO X 2) expose 0x2202 EXTENDED_ADJUSTABLE_DPI,
older ones 0x2201 ADJUSTABLE_DPI. While the mouse runs its onboard profiles
(0x8100) it refuses DPI writes, so a set switches it to host mode first; it
returns to its saved profile after a power cycle. Prints one JSON object:

    logi-dpi.py            {"dpi": 1600, "min": 100, "max": 32000, "step": 50}
    logi-dpi.py set 800    {"dpi": 800, ...}

Exit 0 with a reading, 2 when the receiver is plugged in but not readable,
1 when there is nothing to report (unplugged, mouse asleep, or no answer).
"""

import errno
import json
import os
import select
import sys
import time

VID = 0x046D
RECEIVERS = (0xC539, 0xC53A, 0xC53F, 0xC547, 0xC54D)
USAGE_PAGE = b"\x06\x00\xff"
REPORT_LONG = 0x11
LONG_LEN = 20
SWID = 0x0B
FEATURE_DPI = 0x2201
FEATURE_XDPI = 0x2202
FEATURE_PROFILES = 0x8100
MODE_HOST = 0x02
DPI_MIN = 50
DPI_MAX = 44000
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
        if not any(f"0000{VID:04X}:0000{pid:04X}" in uevent for pid in RECEIVERS):
            continue
        if not descriptor.startswith(USAGE_PAGE):
            continue
        yield "/dev/" + name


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


def request(fd, index, feature, function, params=b"", timeout=0.5):
    """Send one long HID++ 2.0 request; return the reply params or None."""
    packet = bytearray(LONG_LEN)
    packet[0] = REPORT_LONG
    packet[1] = index
    packet[2] = feature
    packet[3] = ((function & 0x0F) << 4) | SWID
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
        if len(data) < 5 or data[1] != index:
            continue
        # HID++ 1.0 error (0x8F) or 2.0 error (0xFF) for this request.
        if data[2] in (0x8F, 0xFF) and data[3] == feature and data[4] == packet[3]:
            return None
        if data[0] == REPORT_LONG and data[2] == feature and data[3] == packet[3]:
            return data[4:]


def feature_index(fd, index, feature, timeout=0.5):
    reply = request(fd, index, 0x00, 0, bytes([feature >> 8, feature & 0xFF]), timeout)
    if reply and reply[0] != 0:
        return reply[0]
    return None


def find_mouse(fd):
    """Return (device index, feature index, extended) for the first DPI-capable device."""
    for index in range(1, 7):
        feature = feature_index(fd, index, FEATURE_XDPI, 0.3)
        if feature:
            return index, feature, True
        feature = feature_index(fd, index, FEATURE_DPI, 0.3)
        if feature:
            return index, feature, False
    return None


def parse_words(data):
    """Split a DPI list into (values, step); 0xE000+ words are step markers."""
    values = []
    step = 0
    for i in range(0, len(data) - 1, 2):
        word = (data[i] << 8) | data[i + 1]
        if word == 0:
            break
        if word >= 0xE000:
            step = word & 0x1FFF
        else:
            values.append(word)
    return values, step


def dpi_range(fd, index, feature, extended):
    if not extended:
        reply = request(fd, index, feature, 1, b"\x00")
        values, step = parse_words(reply[1:] if reply else b"")
    else:
        # Ranges span pages of 13 bytes; a word can straddle a page break.
        blob = bytearray()
        for page in range(8):
            reply = request(fd, index, feature, 2, bytes([0, 0, page]))
            if not reply or reply[2] != page:
                break
            chunk = reply[3:16]
            blob += chunk
            if b"\x00\x00" in bytes(blob[len(blob) - len(chunk) - 1:]):
                break
        values, step = parse_words(bytes(blob))
        # The finest step matters only near the low end; report none.
        step = 0
    if not values:
        return None
    return min(values), max(values), step


def current_dpi(fd, index, feature, extended):
    reply = request(fd, index, feature, 5 if extended else 2, b"\x00")
    if not reply or len(reply) < 3:
        return None
    return (reply[1] << 8) | reply[2]


def host_mode(fd, index):
    feature = feature_index(fd, index, FEATURE_PROFILES)
    if not feature:
        return True
    mode = request(fd, index, feature, 2)
    if mode and mode[0] == MODE_HOST:
        return True
    return request(fd, index, feature, 1, bytes([MODE_HOST])) is not None


def set_dpi(fd, index, feature, extended, dpi):
    hi, lo = dpi >> 8, dpi & 0xFF
    if not extended:
        return request(fd, index, feature, 3, bytes([0, hi, lo])) is not None
    if not host_mode(fd, index):
        return False
    lod = 0x02
    reply = request(fd, index, feature, 5, b"\x00")
    if reply and len(reply) >= 10:
        lod = reply[9]
    return request(fd, index, feature, 6, bytes([0, hi, lo, hi, lo, lod])) is not None


def emit(dpi, span):
    low, high, step = span if span else (0, 0, 0)
    json.dump(
        {"dpi": dpi, "min": low, "max": high, "step": step},
        sys.stdout,
        separators=(",", ":"),
    )
    sys.stdout.write("\n")
    sys.stdout.flush()


def main(argv):
    target = None
    if len(argv) >= 3 and argv[1] == "set":
        if not argv[2].isdigit():
            return 1
        target = int(argv[2])
        if not DPI_MIN <= target <= DPI_MAX:
            return 1
    try:
        fd = open_receiver()
    except PermissionError:
        return 2
    if fd is None:
        return 1
    try:
        drain(fd)
        found = find_mouse(fd)
        if found is None:
            return 1
        index, feature, extended = found
        span = dpi_range(fd, index, feature, extended)
        if target is not None:
            if span:
                low, high, step = span
                target = max(low, min(high, target))
                if step:
                    target = low + round((target - low) / step) * step
            if not set_dpi(fd, index, feature, extended, target):
                return 1
        dpi = current_dpi(fd, index, feature, extended)
    finally:
        os.close(fd)
    if dpi is None:
        return 1
    emit(dpi, span)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except BrokenPipeError:
        sys.exit(1)
    except Exception:
        sys.exit(1)
