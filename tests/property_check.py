#!/usr/bin/python3 -I
"""Property-based tests for omarchy-mouse-battery Python helpers."""

import importlib.util
import pathlib
import sys
import tempfile

sys.dont_write_bytecode = True

from hypothesis import given, settings, strategies as st

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / "bin" / name)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


logi = load("logi-dpi.py")
hs80 = load("hs80-battery.py")
steam = load("steam-controller-battery.py")
accel = load("mouse-accel.py")


@settings(max_examples=120)
@given(
    words=st.lists(st.integers(1, 0xFFFF), min_size=0, max_size=24),
    target=st.integers(1, 60000),
)
def test_logi_parse_spans_and_snap_never_emit_step_markers(words, target):
    """Commit 7ad517d + regression: parse_spans never treats a step marker as high DPI; snap returns reachable value."""
    spans = logi.parse_spans(words)
    for lo, hi, step in spans:
        assert lo <= hi
        assert (hi >> 13) != 0b111
        if step == 0:
            assert lo == hi
    snapped = logi.snap(target, spans)
    if spans:
        assert any(lo <= snapped <= hi for lo, hi, _ in spans)
    else:
        assert snapped == target


@settings(max_examples=120)
@given(tenths=st.integers(0, 65535), bitmap=st.integers(0, 255))
def test_hs80_percent_and_children(tenths, bitmap):
    """Commit 7b1a80b & 6c2aeed: HS80 tenths-of-percent decoding never maps 1% to 100%, rejects >1000."""
    raw = bytes([tenths & 0xFF, (tenths >> 8) & 0xFF])
    pct = hs80.percent_of(raw)
    if tenths <= 1000:
        assert pct == int(round(tenths / 10))
        assert 0 <= pct <= 100
        if tenths == 10:
            assert pct == 1
    else:
        assert pct is None

    kids = hs80.children_of(bytes([bitmap]))
    assert len(kids) >= 1
    assert all(0 <= c <= 7 for c in kids)


@settings(max_examples=120)
@given(
    rid=st.integers(0, 255),
    state=st.integers(0, 255),
    pct=st.integers(0, 255),
    length=st.integers(0, 32),
)
def test_steam_controller_report_parsing(rid, state, pct, length):
    """Commit 7e2f669: Steam Controller parser strictly validates report ID, length, state, and percent."""
    buf = bytearray(length)
    if length >= 1:
        buf[0] = rid
    if length >= 2:
        buf[1] = state
    if length >= 3:
        buf[2] = pct
    res = steam.parse(bytes(buf))
    valid = length >= steam.REPORT_LEN and rid == steam.REPORT_ID and state in (1, 2, 3, 4) and pct <= 100
    if valid:
        assert res == (pct, state in (2, 3, 4), state == 4)
    else:
        assert res is None


@settings(max_examples=60)
@given(
    mode=st.sampled_from(["flat", "adaptive"]),
    prefix=st.text(alphabet="abcdefghijklmnopqrstuvwxyz0123456789 _=\n{}", max_size=40),
)
def test_mouse_accel_idempotent_and_rejects_dangling_symlinks(mode, prefix):
    """Commit 699dcb4 + regression: update_input_lua is idempotent; persist_profile rejects dangling symlinks."""
    once = accel.update_input_lua(prefix, mode)
    twice = accel.update_input_lua(once, mode)
    assert once == twice
    assert f'accel_profile = "{mode}"' in once

    with tempfile.TemporaryDirectory() as tmp:
        link = pathlib.Path(tmp) / "dangling.lua"
        link.symlink_to(pathlib.Path(tmp) / "nonexistent.lua")
        try:
            accel.persist_profile(link, mode)
        except RuntimeError:
            pass
        else:
            raise AssertionError("persist_profile accepted dangling symlink!")


def main():
    test_logi_parse_spans_and_snap_never_emit_step_markers()
    test_hs80_percent_and_children()
    test_steam_controller_report_parsing()
    test_mouse_accel_idempotent_and_rejects_dangling_symlinks()
    print("All 4 Hypothesis property suites passed!")


if __name__ == "__main__":
    main()
