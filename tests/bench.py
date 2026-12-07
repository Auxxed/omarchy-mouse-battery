#!/usr/bin/python3 -I
import importlib.util
import os
import pathlib
import sys
import tempfile
import time

sys.dont_write_bytecode = True

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / "bin" / name)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


logi = load("logi-dpi.py")
hs80 = load("hs80-battery.py")


def bench(name, fn, iters):
    for _ in range(min(5, iters)):
        fn()
    t0 = time.perf_counter()
    for _ in range(iters):
        fn()
    dt = (time.perf_counter() - t0) / iters
    print(f"{name:34s}: {dt*1e3:8.3f} ms/op ({dt*1e6:8.1f} us/op)")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        # 32 hidraw nodes: 30 unrelated devices, 1 Logitech receiver, 1 HS80 receiver
        for i in range(32):
            d = pathlib.Path(tmp) / f"hidraw{i}" / "device"
            d.mkdir(parents=True)
            if i == 15:
                (d / "uevent").write_text("HID_ID=0003:0000046D:0000C547\n")
                (d / "report_descriptor").write_bytes(b"\x06\x00\xff" + b"\x00" * 512)
            elif i == 25:
                (d / "uevent").write_text("HID_ID=0003:00001B1C:00000A6B\n")
                (d / "report_descriptor").write_bytes(b"\x00" * 200 + b"\x06\x42\xff" + b"\x00" * 200)
            else:
                (d / "uevent").write_text(f"HID_ID=0003:00001234:0000{i:04X}\n")
                (d / "report_descriptor").write_bytes(b"\x05\x01\x09\x06" + b"\x00" * 512)

        logi.HIDRAW_ROOT = tmp
        hs80.HIDRAW_ROOT = tmp

        bench("logi.candidates(32 hidraws)", lambda: list(logi.candidates()), 400)
        bench("hs80.candidates(32 hidraws)", lambda: list(hs80.candidates()), 400)

        blob = bytes([0x00, 0x64, 0xE0, 0x32, 0x0F, 0xA0, 0xE0, 0x64, 0x64, 0x00, 0xE0, 0xC8, 0xAB, 0xE0, 0x00, 0x00]) * 8
        bench("logi.words_of + parse_spans", lambda: logi.parse_spans(logi.words_of(blob)), 5000)


if __name__ == "__main__":
    main()
