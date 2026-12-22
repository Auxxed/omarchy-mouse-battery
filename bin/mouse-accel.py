#!/usr/bin/python3 -I
"""Read, toggle, and persist Hyprland's input:accel_profile (flat / adaptive).

Usage:
    mouse-accel.py                  print current profile ("flat" or "adaptive")
    mouse-accel.py set flat|adaptive
    mouse-accel.py toggle
"""

import errno
import json
import os
import pathlib
import re
import secrets
import stat
import subprocess
import sys

sys.dont_write_bytecode = True

HYPRCTL = "/usr/bin/hyprctl"
VALID_MODES = ("flat", "adaptive")
DEFAULT_CONFIG = pathlib.Path.home() / ".config" / "hypr" / "input.lua"

# Match an active (non-commented) accel_profile assignment line in Lua.
ACCEL_LINE_RE = re.compile(
    r'^([ \t]*)accel_profile\s*=\s*"[^"]*"([ \t]*,?[ \t]*(?:--.*)?)$',
    re.MULTILINE,
)
# Match an active (non-commented) `input = {` block header.
INPUT_BLOCK_RE = re.compile(r"^([ \t]*)input\s*=\s*\{[ \t]*$", re.MULTILINE)


def normalize_mode(raw):
    value = str(raw or "").strip().lower()
    return "flat" if value == "flat" else "adaptive"


def read_current():
    proc = subprocess.run(
        [HYPRCTL, "-j", "getoption", "input:accel_profile"],
        capture_output=True,
        text=True,
        timeout=3,
        check=False,
    )
    if proc.returncode != 0:
        return None
    try:
        data = json.loads(proc.stdout)
    except ValueError:
        return None
    if not isinstance(data, dict):
        return None
    return normalize_mode(data.get("str"))


def apply_live(mode):
    if mode not in VALID_MODES:
        raise ValueError("invalid mode")
    # A Lua config takes `eval`; the older hyprlang one takes `keyword`.
    # hyprctl exits 0 for a request it does not know, so only "ok" counts.
    for request in (["eval", 'hl.config({ input = { accel_profile = "%s" } })' % mode],
                    ["keyword", "input:accel_profile", mode]):
        proc = subprocess.run(
            [HYPRCTL, *request],
            capture_output=True,
            text=True,
            timeout=3,
            check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip() == "ok":
            return
    raise RuntimeError("Hyprland did not take the new acceleration profile")


def update_input_lua(text, mode):
    if mode not in VALID_MODES:
        raise ValueError("invalid mode")
    if ACCEL_LINE_RE.search(text):
        return ACCEL_LINE_RE.sub(
            lambda m: f'{m.group(1)}accel_profile = "{mode}"{m.group(2)}',
            text,
            count=1,
        )
    match = INPUT_BLOCK_RE.search(text)
    if match:
        indent = match.group(1) + "  "
        pos = match.end()
        return text[:pos] + f'\n{indent}accel_profile = "{mode}",' + text[pos:]
    sep = "" if (not text or text.endswith("\n")) else "\n"
    return text + sep + f'\nhl.config({{\n  input = {{\n    accel_profile = "{mode}",\n  }},\n}})\n'


def persist_profile(path, mode):
    path = pathlib.Path(path)
    try:
        st = path.lstat()
    except FileNotFoundError:
        path.parent.mkdir(parents=True, exist_ok=True)
        original = ""
        file_mode = 0o600
    else:
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():
            raise RuntimeError("refusing to edit non-regular config file")
        try:
            rfd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
        except OSError as exc:
            if exc.errno == errno.ELOOP:
                raise RuntimeError("refusing to edit non-regular config file") from exc
            raise
        with os.fdopen(rfd, "r", encoding="utf-8") as handle:
            rst = os.fstat(handle.fileno())
            if not stat.S_ISREG(rst.st_mode) or rst.st_uid != os.geteuid():
                raise RuntimeError("refusing to edit non-regular config file")
            file_mode = stat.S_IMODE(rst.st_mode) & 0o777
            original = handle.read()
    updated = update_input_lua(original, mode)
    if updated == original:
        return
    tmp = path.with_name(f".{path.name}.{secrets.token_hex(6)}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            fd = -1
            handle.write(updated)
            handle.flush()
            os.fchmod(handle.fileno(), file_mode)
            os.fsync(handle.fileno())
        os.replace(tmp, path)
    except BaseException:
        if fd >= 0:
            os.close(fd)
        try:
            tmp.unlink()
        except OSError:
            pass
        raise


def main(argv):
    if len(argv) == 1:
        current = read_current()
        if current is None:
            return 1
        sys.stdout.write(current + "\n")
        return 0

    cmd = argv[1]
    if cmd == "set" and len(argv) == 3 and argv[2] in VALID_MODES:
        mode = argv[2]
    elif cmd == "toggle" and len(argv) == 2:
        current = read_current()
        if current is None:
            return 1
        mode = "adaptive" if current == "flat" else "flat"
    else:
        sys.stderr.write("usage: mouse-accel.py [set flat|adaptive | toggle]\n")
        return 2

    apply_live(mode)
    try:
        persist_profile(DEFAULT_CONFIG, mode)
    except Exception as exc:
        sys.stderr.write(f"warning: could not persist to {DEFAULT_CONFIG}: {exc}\n")
    sys.stdout.write(mode + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
