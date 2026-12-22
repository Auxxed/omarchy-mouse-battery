#!/usr/bin/python3 -I
"""Tests for bin/hs80-battery.py and bin/logi-dpi.py.

Fake devices answer over a SOCK_SEQPACKET socket pair, which keeps report
boundaries the way a hidraw node does, and a fake sysfs tree stands in for
/sys/class/hidraw. Nothing here opens a real device.

    python3 -I tests/test_readers.py
"""

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import pathlib
import socket
import stat
import subprocess
import tempfile
import threading
import time
import unittest

BIN = pathlib.Path(__file__).resolve().parents[1] / "bin"


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, BIN / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


hs80 = load("hs80", "hs80-battery.py")
logi = load("logi", "logi-dpi.py")
steam = load("steam", "steam-controller-battery.py")
hsc = load("hsc", "headsetcontrol-battery.py")


class FakeDevice:
    """One end of a socket pair, answered by `respond` on a thread."""

    def __init__(self, respond):
        self.host, self.dev = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.respond = respond
        self.writes = []
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    @property
    def fd(self):
        return self.host.fileno()

    def serve(self):
        while True:
            try:
                packet = self.dev.recv(256)
            except OSError:
                return
            if not packet:
                return
            self.writes.append(bytes(packet))
            for reply in self.respond(bytes(packet)) or []:
                self.dev.send(bytes(reply))

    def close(self):
        for sock in (self.host, self.dev):
            try:
                sock.close()
            except OSError:
                pass


def make_sysfs(root, nodes):
    """nodes: {"hidrawN": (uevent text, descriptor bytes, {child: uevent})}."""
    for name, (uevent, descriptor, children) in nodes.items():
        device = os.path.join(root, name, "device")
        os.makedirs(device)
        with open(os.path.join(device, "uevent"), "w") as f:
            f.write(uevent)
        with open(os.path.join(device, "report_descriptor"), "wb") as f:
            f.write(descriptor)
        for child, child_uevent in (children or {}).items():
            os.makedirs(os.path.join(device, child))
            with open(os.path.join(device, child, "uevent"), "w") as f:
                f.write(child_uevent)


def hid_uevent(vid, pid, name="x"):
    return f"DRIVER=hid-generic\nHID_ID=0003:0000{vid:04X}:0000{pid:04X}\nHID_NAME={name}\n"


# --- HS80 -----------------------------------------------------------------


def bragi(props, notify_first=False):
    """A Bragi device answering GET for (child, prop) -> value bytes."""

    def respond(packet):
        out = []
        if notify_first:
            out.append(bytes([0x03, 0x08, 0x01, 0x0F, 0x00, 0x99, 0x99]) + bytes(57))
        child = packet[1] & 0x07
        if packet[2] == 0x02:
            value = props.get((child, packet[3]))
            if value is None:
                out.append(bytes([0x01, packet[1], 0x02, 0x05]) + bytes(60))
            else:
                out.append(bytes([0x01, packet[1], 0x02, 0x00]) + value + bytes(60 - len(value)))
        return out

    return respond


def tenths(pct10):
    return bytes([pct10 & 0xFF, pct10 >> 8])


class Hs80Tests(unittest.TestCase):
    def setUp(self):
        self.devices = []

    def tearDown(self):
        for d in self.devices:
            d.close()

    def device(self, respond):
        d = FakeDevice(respond)
        self.devices.append(d)
        return d

    def test_level_is_tenths_of_a_percent(self):
        self.assertEqual(hs80.percent_of(tenths(390)), 39)
        self.assertEqual(hs80.percent_of(tenths(1000)), 100)
        self.assertEqual(hs80.percent_of(tenths(9)), 1)
        self.assertEqual(hs80.percent_of(tenths(0)), 0)

    def test_impossible_levels_are_rejected(self):
        self.assertIsNone(hs80.percent_of(tenths(1001)))
        self.assertIsNone(hs80.percent_of(b"\x05"))
        self.assertIsNone(hs80.percent_of(None))

    def test_children_come_from_the_bitmap(self):
        self.assertEqual(hs80.children_of(b"\x02"), [1])
        self.assertEqual(hs80.children_of(b"\x06"), [1, 2])
        self.assertEqual(hs80.children_of(None), [1, 0])

    def test_cable_reads_the_root_device(self):
        d = self.device(bragi({(0, 0x0F): tenths(555), (0, 0x10): b"\x01"}))
        self.assertEqual(hs80.read_bragi(d.fd, True, False), (56, True, False))

    def test_receiver_reads_the_listed_headset(self):
        d = self.device(bragi({(0, 0x36): b"\x02", (1, 0x0F): tenths(1000), (1, 0x10): b"\x03"}))
        self.assertEqual(hs80.read_bragi(d.fd, False, False), (100, False, True))

    def test_status_two_is_on_battery_not_full(self):
        # The real HS80 answers 02 unplugged at 89% (raw level 7a03).
        d = self.device(bragi({(0, 0x36): b"\x02", (1, 0x0F): bytes.fromhex("7a03"), (1, 0x10): b"\x02"}))
        self.assertEqual(hs80.read_bragi(d.fd, False, False), (89, False, False))

    def test_headset_off_is_one_write(self):
        d = self.device(bragi({(0, 0x36): b"\x00"}))
        with self.assertRaises(hs80.HeadsetOff):
            hs80.read_bragi(d.fd, False, False)
        self.assertEqual(len(d.writes), 1)

    def test_no_bitmap_tries_child_one_then_the_root(self):
        d = self.device(bragi({(0, 0x0F): tenths(420), (0, 0x10): b"\x00"}))
        self.assertEqual(hs80.read_bragi(d.fd, False, False), (42, False, False))
        asked = [(w[1] & 0x07, w[3]) for w in d.writes]
        self.assertEqual(asked[0], (0, 0x36))
        self.assertIn((1, 0x0F), asked)

    def test_notifications_between_answers_are_skipped(self):
        d = self.device(bragi({(0, 0x0F): tenths(700), (0, 0x10): b"\x00"}, notify_first=True))
        self.assertEqual(hs80.read_bragi(d.fd, True, False), (70, False, False))

    def test_a_silent_device_gives_no_reading(self):
        d = self.device(lambda packet: [])
        self.assertIsNone(hs80.get_prop(d.fd, 0, 0x0F, 0.05))

    def test_legacy_status_events(self):
        def respond(packet):
            if packet[2] != 0x09:
                return []
            return [bytes([0x01, 0x08, 0x01, 0x0F, 0x00]) + tenths(250),
                    bytes([0x01, 0x08, 0x01, 0x10, 0x00, 0x01])]

        d = self.device(respond)
        self.assertEqual(hs80.read_legacy(d.fd, False), (25, True, False))

    def test_candidates_put_the_cable_first_and_skip_other_interfaces(self):
        with tempfile.TemporaryDirectory() as root:
            make_sysfs(root, {
                "hidraw1": (hid_uevent(0x1B1C, 0x0A6B), b"\x06\x42\xff\x09", {}),
                "hidraw2": (hid_uevent(0x1B1C, 0x0A69), b"\x06\x42\xff\x09", {}),
                "hidraw3": (hid_uevent(0x1B1C, 0x0A6B), b"\x05\x0c\x09\x01", {}),
                "hidraw4": (hid_uevent(0x046D, 0xC54D), b"\x06\x42\xff\x09", {}),
            })
            old = hs80.HIDRAW_ROOT
            hs80.HIDRAW_ROOT = root
            try:
                found = list(hs80.candidates())
            finally:
                hs80.HIDRAW_ROOT = old
        self.assertEqual(found, [("/dev/hidraw2", 0x0A69), ("/dev/hidraw1", 0x0A6B)])

    def run_main(self, nodes, outcomes):
        """outcomes: path -> reading tuple, None, or an OSError to raise."""
        old_candidates, old_read = hs80.candidates, hs80.read_node

        def read_node(path, pid, probe):
            outcome = outcomes[path]
            if isinstance(outcome, OSError):
                raise outcome
            return outcome

        hs80.candidates = lambda: iter(nodes)
        hs80.read_node = read_node
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                code = hs80.main(["hs80-battery.py"])
        finally:
            hs80.candidates, hs80.read_node = old_candidates, old_read
        return code, out.getvalue()

    def test_main_prints_one_json_reading(self):
        code, out = self.run_main([("/dev/a", 0x0A69)], {"/dev/a": (80, False, False)})
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out), {"percent": 80, "charging": False, "full": False, "wired": True})

    def test_main_exit_codes(self):
        self.assertEqual(self.run_main([], {})[0], 1)
        self.assertEqual(self.run_main([("/dev/a", 0x0A6B)], {"/dev/a": None})[0], 3)
        self.assertEqual(self.run_main([("/dev/a", 0x0A6B)], {"/dev/a": PermissionError(13, "denied")})[0], 2)

    def test_a_readable_node_wins_over_a_denied_one(self):
        code, out = self.run_main(
            [("/dev/a", 0x0A69), ("/dev/b", 0x0A6B)],
            {"/dev/a": PermissionError(13, "denied"), "/dev/b": (33, False, False)},
        )
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["wired"], False)


# --- Logitech -------------------------------------------------------------


class FakeLogi:
    """A Lightspeed receiver with one HID++ 2.0 mouse in `slot`."""

    def __init__(
        self,
        slot=1,
        extended=True,
        onboard=True,
        offline=False,
        stale_first=False,
        fail_dpi_write=False,
        fail_mode_read=False,
        fail_readback_after_write=False,
    ):
        self.slot = slot
        self.extended = extended
        self.mode = 1 if onboard else 2
        self.mode_history = []
        self.offline = offline
        self.stale_first = stale_first
        self.fail_dpi_write = fail_dpi_write
        self.fail_mode_read = fail_mode_read
        self.fail_readback_after_write = fail_readback_after_write
        self.wrote_dpi = False
        self.dpi = 800
        # Index 0 is the root feature. PRO X 2 has 0x2202 at 9, 0x8100 at 0x0D.
        self.features = {0x2202 if extended else 0x2201: 9, 0x8100: 0x0D}
        # 100..1000 by 10, then 1000..44000 by 50; 14 bytes, so it straddles
        # the 13-byte pages of getDpiRanges.
        words = [100, 0xE000 | 10, 1000, 0xE000 | 50, 44000, 0]
        self.ranges = b"".join(w.to_bytes(2, "big") for w in words)
        self.rejected_onboard_write = False

    def reply(self, packet, payload):
        return bytes([0x11, packet[1], packet[2], packet[3]]) + bytes(payload) + bytes(16 - len(payload))

    def error(self, packet, code=0x02):
        return bytes([0x11, packet[1], 0xFF, packet[2], packet[3], code]) + bytes(14)

    def __call__(self, packet):
        index, feature, tag = packet[1], packet[2], packet[3]
        fn = tag >> 4
        params = packet[4:]
        out = []
        if self.stale_first:
            self.stale_first = False
            # An answer to someone else's request: same feature, other swid.
            out.append(bytes([0x11, index, feature, (tag & 0xF0) | ((tag + 1) & 0x0F)]) + b"\xEE" * 16)
        if index != self.slot or self.offline:
            out.append(bytes([0x10, index, 0x8F, feature, tag, 0x08, 0x00]))
            return out
        if feature == 0:
            wanted = (params[0] << 8) | params[1]
            out.append(self.reply(packet, [self.features.get(wanted, 0), 0, 0]))
        elif feature == 9 and self.extended:
            if fn == 2:
                page = params[2]
                chunk = self.ranges[page * 13:(page + 1) * 13]
                out.append(self.reply(packet, [0, 0, page] + list(chunk)))
            elif fn == 5:
                if self.fail_readback_after_write and self.wrote_dpi:
                    out.append(self.error(packet, 0x05))
                else:
                    out.append(self.reply(packet, [0, self.dpi >> 8, self.dpi & 0xFF, 0x03, 0x20, 0, 0, 0, 0, 0x02]))
            elif fn == 6:
                if self.mode == 1:
                    self.rejected_onboard_write = True
                    out.append(self.error(packet, 0x05))
                elif self.fail_dpi_write:
                    out.append(self.error(packet, 0x05))
                else:
                    self.dpi = (params[1] << 8) | params[2]
                    self.wrote_dpi = True
                    out.append(self.reply(packet, list(params[:6])))
        elif feature == 9:
            if fn == 1:
                out.append(self.reply(packet, [0, 0x01, 0x90, 0x03, 0x20, 0x06, 0x40, 0, 0]))
            elif fn == 2:
                out.append(self.reply(packet, [0, self.dpi >> 8, self.dpi & 0xFF, 0x03, 0x20]))
            elif fn == 3:
                self.dpi = (params[1] << 8) | params[2]
                out.append(self.reply(packet, list(params[:3])))
        elif feature == 0x0D:
            if fn == 2:
                if self.fail_mode_read:
                    out.append(self.error(packet, 0x05))
                else:
                    out.append(self.reply(packet, [self.mode]))
            elif fn == 1:
                self.mode = params[0]
                self.mode_history.append(self.mode)
                out.append(self.reply(packet, [self.mode]))
        return out


class LogiTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.devices = []

    def tearDown(self):
        for d in self.devices:
            d.close()

    def fake(self, **kw):
        mouse = FakeLogi(**kw)
        d = FakeDevice(mouse)
        self.devices.append(d)
        return mouse, d

    def test_dpi_list_parsing(self):
        words = logi.words_of(bytes.fromhex("0064e00a03e8e032abe00000"))
        self.assertEqual(words, [100, 0xE00A, 1000, 0xE032, 44000])
        self.assertIsNone(logi.words_of(bytes.fromhex("0064")))
        self.assertEqual(logi.parse_spans(words), [(100, 1000, 10), (1000, 44000, 50)])
        self.assertEqual(logi.parse_spans([400, 800, 1600]), [(400, 400, 0), (800, 800, 0), (1600, 1600, 0)])

    def test_snap_to_the_nearest_step_the_sensor_takes(self):
        spans = [(100, 1000, 10), (1000, 44000, 50)]
        self.assertEqual(logi.snap(853, spans), 850)
        self.assertEqual(logi.snap(1030, spans), 1050)
        self.assertEqual(logi.snap(50, spans), 100)
        self.assertEqual(logi.snap(60000, spans), 44000)
        self.assertEqual(logi.snap(1234, []), 1234)
        self.assertEqual(logi.snap(1000, [(400, 400, 0), (1600, 1600, 0)]), 400)

    def test_paired_slots_come_from_child_nodes_only(self):
        make_sysfs(self.root, {"hidraw5": (hid_uevent(0x046D, 0xC54D), b"\x06\x00\xff", {
            "0003:046D:4093.0007": "HID_PHYS=usb-0000:00:14.0-3/input2:1\n",
            "0003:046D:4094.0008": "HID_PHYS=usb-0000:00:14.0-3/input2:3\n",
            "0003:1B1C:0A6B.0009": "HID_PHYS=usb-0000:00:14.0-3/input2:4\n",
            "0003:046D:4095.000A": "HID_PHYS=usb-0000:00:14.0-3/input2:9\n",
        })})
        old = logi.HIDRAW_ROOT
        logi.HIDRAW_ROOT = self.root
        try:
            self.assertEqual(logi.paired_slots("hidraw5"), [1, 3])
        finally:
            logi.HIDRAW_ROOT = old

    def test_candidates_are_the_hidpp_interface_of_known_receivers(self):
        make_sysfs(self.root, {
            "hidraw1": (hid_uevent(0x046D, 0xC54D), b"\x05\x01\x09\x02", {}),
            "hidraw2": (hid_uevent(0x046D, 0xC54D), b"\x06\x00\xff\x09", {}),
            "hidraw3": (hid_uevent(0x046D, 0xC999), b"\x06\x00\xff\x09", {}),
        })
        old = logi.HIDRAW_ROOT
        logi.HIDRAW_ROOT = self.root
        try:
            self.assertEqual(list(logi.candidates()), ["hidraw2"])
        finally:
            logi.HIDRAW_ROOT = old

    def test_a_stale_answer_is_not_taken_for_this_request(self):
        _mouse, d = self.fake(stale_first=True)
        self.assertEqual(logi.feature_index(d.fd, 1, 0x2202), 9)

    def test_an_unlinked_mouse_is_offline(self):
        _mouse, d = self.fake(offline=True)
        with self.assertRaises(logi.Offline):
            logi.find_mouse(d.fd, [1])

    def test_extended_ranges_are_joined_across_pages(self):
        _mouse, d = self.fake()
        self.assertEqual(logi.dpi_spans(d.fd, 1, 9, True), [(100, 1000, 10), (1000, 44000, 50)])

    def test_legacy_dpi_list(self):
        _mouse, d = self.fake(extended=False)
        self.assertEqual(logi.dpi_spans(d.fd, 1, 9, False), [(400, 400, 0), (800, 800, 0), (1600, 1600, 0)])
        self.assertEqual(logi.current_dpi(d.fd, 1, 9, False), 800)

    def run_main(self, mouse_kw, argv):
        mouse, d = self.fake(**mouse_kw)
        make_sysfs(self.root, {"hidraw5": (hid_uevent(0x046D, 0xC54D), b"\x06\x00\xff", {
            "0003:046D:4093.0007": "HID_PHYS=usb-0000:00:14.0-3/input2:1\n",
        })})
        dup = os.dup(d.fd)  # main closes the descriptor it is given
        old_root, old_open = logi.HIDRAW_ROOT, logi.open_receiver
        logi.HIDRAW_ROOT = self.root
        logi.open_receiver = lambda: (dup, "hidraw5")
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                code = logi.main(["logi-dpi.py"] + argv)
        finally:
            logi.HIDRAW_ROOT, logi.open_receiver = old_root, old_open
        return code, (json.loads(out.getvalue()) if out.getvalue() else None), mouse

    def test_read(self):
        code, data, _ = self.run_main({}, [])
        self.assertEqual(code, 0)
        self.assertEqual(data, {"dpi": 800, "min": 100, "max": 44000, "onboard": True})

    def test_set_snaps_and_switches_to_host_mode_first(self):
        code, data, mouse = self.run_main({}, ["set", "1234"])
        self.assertEqual(code, 0)
        self.assertEqual(data["dpi"], 1250)
        self.assertIs(data["onboard"], False)
        self.assertFalse(mouse.rejected_onboard_write)

    def test_onboard_hands_control_back(self):
        code, data, mouse = self.run_main({"onboard": False}, ["onboard"])
        self.assertEqual(code, 0)
        self.assertIs(data["onboard"], True)
        self.assertEqual(mouse.mode, 1)

    def test_set_restores_onboard_mode_when_dpi_write_fails(self):
        code, data, mouse = self.run_main({"onboard": True, "fail_dpi_write": True}, ["set", "1200"])
        self.assertEqual(code, 3)
        self.assertIsNone(data)
        self.assertEqual(mouse.mode, 1)
        self.assertEqual(mouse.mode_history, [2, 1])
        self.assertEqual(mouse.dpi, 800)

    def test_set_dpi_direct_restores_onboard_mode_on_failure(self):
        mouse, d = self.fake(onboard=True, fail_dpi_write=True)
        self.assertFalse(logi.set_dpi(d.fd, 1, 9, True, 0x0D, 1200))
        self.assertEqual(mouse.mode, 1)
        self.assertEqual(mouse.mode_history, [2, 1])

    def test_set_preserves_host_mode_when_already_host_and_write_fails(self):
        code, data, mouse = self.run_main({"onboard": False, "fail_dpi_write": True}, ["set", "1200"])
        self.assertEqual(code, 3)
        self.assertIsNone(data)
        self.assertEqual(mouse.mode, 2)
        self.assertEqual(mouse.mode_history, [])

    def test_set_refuses_mode_switch_when_current_mode_is_unknown(self):
        code, data, mouse = self.run_main({"onboard": True, "fail_mode_read": True}, ["set", "1200"])
        self.assertEqual(code, 3)
        self.assertIsNone(data)
        self.assertEqual(mouse.mode, 1)
        self.assertEqual(mouse.mode_history, [])

    def test_set_restores_onboard_mode_when_readback_fails(self):
        code, data, mouse = self.run_main({"onboard": True, "fail_readback_after_write": True}, ["set", "1200"])
        self.assertEqual(code, 3)
        self.assertIsNone(data)
        self.assertEqual(mouse.mode, 1)
        self.assertEqual(mouse.mode_history, [2, 1])

    def test_offline_mouse_exits_3(self):
        self.assertEqual(self.run_main({"offline": True}, [])[0], 3)

    def test_bad_arguments_are_refused_before_any_device_is_opened(self):
        for argv in (["set"], ["set", "abc"], ["set", "10"], ["set", "999999"], ["set", "-5"], ["dance"],
                     ["onboard", "now"], ["set", "800", "x"]):
            opened = []
            old = logi.open_receiver
            logi.open_receiver = lambda: opened.append(1)
            try:
                self.assertEqual(logi.main(["logi-dpi.py"] + argv), 1, argv)
            finally:
                logi.open_receiver = old
            self.assertEqual(opened, [], argv)


# --- Steam Controller ---------------------------------------------------------


def battery_report(state, percent):
    return bytes([0x43, state, percent]) + bytes(12)


class SteamControllerTests(unittest.TestCase):
    def test_report_layout(self):
        self.assertEqual(steam.parse(battery_report(1, 64)), (64, False, False))
        self.assertEqual(steam.parse(battery_report(2, 30)), (30, True, False))
        self.assertEqual(steam.parse(battery_report(3, 30)), (30, True, False))
        self.assertEqual(steam.parse(battery_report(4, 100)), (100, True, True))
        self.assertIsNone(steam.parse(battery_report(9, 50)))
        self.assertIsNone(steam.parse(battery_report(1, 101)))
        self.assertIsNone(steam.parse(bytes([0x42, 1, 50]) + bytes(12)))
        self.assertIsNone(steam.parse(bytes([0x43, 1, 50])))

    def test_listen_skips_other_reports(self):
        host, dev = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        try:
            host.setblocking(False)
            dev.send(bytes([0x01]) + bytes(63))
            dev.send(battery_report(1, 77))
            self.assertEqual(steam.listen([host.fileno()], 1.0), (77, False, False))
            self.assertIsNone(steam.listen([host.fileno()], 0.2))
        finally:
            host.close()
            dev.close()

    def fake_puck(self, root, devdir, readable=True):
        make_sysfs(root, {"hidraw13": (hid_uevent(0x28DE, 0x1304), b"", {})})
        fifo = os.path.join(devdir, "hidraw13")
        os.mkfifo(fifo)
        if not readable:
            os.chmod(fifo, 0)
        return fifo

    def run_main(self, root, devdir):
        old = steam.HIDRAW_ROOT, steam.DEV_DIR, steam.identity_matches, steam.LISTEN_SECONDS
        steam.HIDRAW_ROOT, steam.DEV_DIR = root, devdir
        steam.identity_matches = lambda fd: True
        steam.LISTEN_SECONDS = 0.5
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                code = steam.main(["steam-controller-battery.py"])
        finally:
            steam.HIDRAW_ROOT, steam.DEV_DIR, steam.identity_matches, steam.LISTEN_SECONDS = old
        return code, out.getvalue()

    def test_main_reads_a_report_and_never_writes(self):
        with tempfile.TemporaryDirectory() as root, tempfile.TemporaryDirectory() as devdir:
            fifo = self.fake_puck(root, devdir)
            opened = []
            real_open = os.open

            def spy(path, flags, *a, **kw):
                opened.append(flags)
                return real_open(path, flags, *a, **kw)

            def writer():
                fd = real_open(fifo, os.O_WRONLY)
                os.write(fd, battery_report(2, 55))
                time.sleep(0.3)
                os.close(fd)

            t = threading.Thread(target=writer)
            t.start()
            os.open = spy
            try:
                code, out = self.run_main(root, devdir)
            finally:
                os.open = real_open
            t.join()
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(out), {"percent": 55, "charging": True, "full": False})
            self.assertTrue(opened and all(f & os.O_ACCMODE == os.O_RDONLY for f in opened))

    def test_main_exit_codes(self):
        with tempfile.TemporaryDirectory() as root, tempfile.TemporaryDirectory() as devdir:
            self.assertEqual(self.run_main(root, devdir)[0], 1)  # no puck
            self.fake_puck(root, devdir)
            self.assertEqual(self.run_main(root, devdir)[0], 3)  # puck, silent controller
        if os.geteuid() != 0:
            with tempfile.TemporaryDirectory() as root, tempfile.TemporaryDirectory() as devdir:
                self.fake_puck(root, devdir, readable=False)
                self.assertEqual(self.run_main(root, devdir)[0], 2)


# --- HeadsetControl --------------------------------------------------------


class HeadsetControlTests(unittest.TestCase):
    def test_pick(self):
        payload = {"devices": [
            {"device": "Dongle", "battery": {"status": "BATTERY_UNAVAILABLE", "level": -1}},
            {"product": "Arctis Nova 7\u202e", "battery": {"status": "BATTERY_CHARGING", "level": 61}},
        ]}
        self.assertEqual(hsc.pick(payload), (61, True, "Arctis Nova 7"))
        self.assertEqual(hsc.pick({"devices": [{"battery": {"status": "BATTERY_UNAVAILABLE", "level": -1}}]}), "")
        self.assertIsNone(hsc.pick({"devices": []}))
        self.assertIsNone(hsc.pick({"devices": [{"device": "no battery cap"}]}))
        self.assertIsNone(hsc.pick([]))
        self.assertEqual(hsc.pick({"devices": [{"battery": {"status": "BATTERY_AVAILABLE", "level": True}}]}), "")
        self.assertEqual(hsc.pick({"devices": [{"battery": {"status": "BATTERY_AVAILABLE", "level": 150}}]}), "")

    def run_fake(self, script):
        with tempfile.TemporaryDirectory() as d:
            fake = os.path.join(d, "headsetcontrol")
            with open(fake, "w") as f:
                f.write("#!/usr/bin/python3\nimport sys, time\n" + script + "\n")
            os.chmod(fake, 0o755)
            old = hsc.HEADSETCONTROL, hsc.TIMEOUT
            hsc.HEADSETCONTROL, hsc.TIMEOUT = fake, 1.0
            out = io.StringIO()
            try:
                with contextlib.redirect_stdout(out):
                    code = hsc.main(["headsetcontrol-battery.py"])
            finally:
                hsc.HEADSETCONTROL, hsc.TIMEOUT = old
            return code, out.getvalue()

    def test_main(self):
        good = json.dumps({"devices": [{"product": "G533", "battery": {"status": "BATTERY_AVAILABLE", "level": 42}}]})
        code, out = self.run_fake("print(" + repr(good) + ")")
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out), {"percent": 42, "charging": False, "name": "G533"})
        self.assertEqual(self.run_fake("time.sleep(30)")[0], 1)  # killed at the time limit
        self.assertEqual(self.run_fake("sys.stdout.write('x' * 200000)")[0], 1)  # over the cap
        self.assertEqual(self.run_fake("print('not json')")[0], 1)
        off = json.dumps({"devices": [{"battery": {"status": "BATTERY_UNAVAILABLE", "level": -1}}]})
        self.assertEqual(self.run_fake("print(" + repr(off) + ")")[0], 3)

    def test_missing_tool(self):
        old = hsc.HEADSETCONTROL
        hsc.HEADSETCONTROL = "/nonexistent/headsetcontrol"
        try:
            self.assertEqual(hsc.main(["x"]), 1)
        finally:
            hsc.HEADSETCONTROL = old


class Cli(unittest.TestCase):
    """bin/mouse-battery's reading of `upower -i`."""

    MOUSE = ("  native-path:          hidpp_battery_0\n  model:                PRO X 2\n"
             "  has history:          yes\n  mouse\n    present:             yes\n"
             "    state:               discharging\n    percentage:          74.5%\n")
    KEYBOARD = ("  model:                Some Keys\n  keyboard\n    state:               discharging\n"
                "    percentage:          40%\n")
    GONE = ("  model:                PRO X 2\n  unknown\n    warning-level:       none\n"
            "    percentage:          0% (should be ignored)\n")
    PAD = ("  model:                Pad\n  gaming-input\n    state:               pending-charge\n"
           "    percentage:          55%\n")

    def read(self, devices):
        loader = importlib.machinery.SourceFileLoader("mouse_battery_cli", str(BIN / "mouse-battery"))
        cli = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(cli)

        def run(argv, **_kw):
            out = "\n".join(devices) if argv[1] == "-e" else devices[argv[2]]
            return subprocess.CompletedProcess(argv, 0, out, "")

        old_run, old_which = cli.subprocess.run, cli.shutil.which
        cli.subprocess.run, cli.shutil.which = run, lambda _name: "/usr/bin/upower"
        try:
            return cli.read_upower()
        finally:
            cli.subprocess.run, cli.shutil.which = old_run, old_which

    def test_kind_and_level_come_from_the_device_section(self):
        base = "/org/freedesktop/UPower/devices/"
        out = self.read({base + "battery_hidpp_battery_0": self.MOUSE, base + "battery_hidpp_battery_1": self.KEYBOARD,
                         base + "battery_hidpp_battery_2": self.GONE, base + "battery_ps_controller": self.PAD})
        self.assertEqual([(d["kind"], d["name"], d["percent"], d["charging"]) for d in out],
                         [("mouse", "PRO X 2", 74, False), ("controller", "Pad", 55, True)])


class MouseAccel(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load("mouse_accel", "mouse-accel.py")

    def test_normalize_mode(self):
        self.assertEqual(self.mod.normalize_mode("flat"), "flat")
        self.assertEqual(self.mod.normalize_mode("FLAT\n"), "flat")
        self.assertEqual(self.mod.normalize_mode("adaptive"), "adaptive")
        self.assertEqual(self.mod.normalize_mode(""), "adaptive")

    def fake_hyprctl(self, answers):
        """Stand in for subprocess.run: answers by verb, as hyprctl prints
        them (it exits 0 for a request it does not know)."""
        calls = []

        def run(argv, **_kw):
            calls.append(argv[1:])
            return subprocess.CompletedProcess(argv, 0, answers.get(argv[1], "unknown request\n"), "")

        old = self.mod.subprocess.run
        self.mod.subprocess.run = run
        self.addCleanup(setattr, self.mod.subprocess, "run", old)
        return calls

    def test_apply_live_speaks_lua(self):
        calls = self.fake_hyprctl({"eval": "ok\n"})
        self.mod.apply_live("adaptive")
        self.assertEqual(calls, [["eval", 'hl.config({ input = { accel_profile = "adaptive" } })']])

    def test_apply_live_falls_back_to_keyword(self):
        calls = self.fake_hyprctl({"keyword": "ok\n"})
        self.mod.apply_live("flat")
        self.assertEqual(calls[-1], ["keyword", "input:accel_profile", "flat"])

    def test_apply_live_does_not_believe_an_unknown_request(self):
        self.fake_hyprctl({})
        with self.assertRaises(RuntimeError):
            self.mod.apply_live("flat")

    def test_update_input_lua_replaces_existing_line(self):
        src = 'hl.config({\n  input = {\n    kb_options = "compose:caps",\n    accel_profile = "flat",\n  },\n})\n-- accel_profile = "flat"\n'
        out = self.mod.update_input_lua(src, "adaptive")
        self.assertIn('    accel_profile = "adaptive",', out)
        self.assertIn('-- accel_profile = "flat"', out)

    def test_update_input_lua_inserts_into_input_block_or_appends(self):
        with_block = 'hl.config({\n  input = {\n    kb_options = "compose:caps",\n  },\n})\n'
        out = self.mod.update_input_lua(with_block, "flat")
        self.assertIn('    accel_profile = "flat",', out)
        empty = '-- comment only\n'
        out2 = self.mod.update_input_lua(empty, "flat")
        self.assertIn('accel_profile = "flat",', out2)
        self.assertIn('hl.config({', out2)

    def test_persist_profile_writes_atomically_and_rejects_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = pathlib.Path(tmp) / "input.lua"
            cfg.write_text('hl.config({\n  input = {\n    accel_profile = "flat",\n  },\n})\n')
            self.mod.persist_profile(cfg, "adaptive")
            self.assertIn('accel_profile = "adaptive"', cfg.read_text())
            link = pathlib.Path(tmp) / "link.lua"
            link.symlink_to(cfg)
            with self.assertRaises(RuntimeError):
                self.mod.persist_profile(link, "flat")

    def test_persist_profile_preserves_permissions_and_defaults_restrictive(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = pathlib.Path(tmp) / "input.lua"
            cfg.write_text('hl.config({\n  input = {\n    accel_profile = "flat",\n  },\n})\n')
            os.chmod(cfg, 0o600)
            self.mod.persist_profile(cfg, "adaptive")
            self.assertEqual(stat.S_IMODE(cfg.lstat().st_mode), 0o600)
            self.assertIn('accel_profile = "adaptive"', cfg.read_text())

            os.chmod(cfg, 0o640)
            self.mod.persist_profile(cfg, "flat")
            self.assertEqual(stat.S_IMODE(cfg.lstat().st_mode), 0o640)

            new_cfg = pathlib.Path(tmp) / "nested" / "input.lua"
            self.mod.persist_profile(new_cfg, "flat")
            self.assertEqual(stat.S_IMODE(new_cfg.lstat().st_mode), 0o600)
            self.assertIn('accel_profile = "flat"', new_cfg.read_text())


if __name__ == "__main__":
    unittest.main()
