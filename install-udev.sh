#!/usr/bin/bash
# One-time: let the seated user read the HS80 receiver's battery reports
# and talk to the Logitech receiver for the DPI picker.
# Run as root: sudo ./install-udev.sh
#
# The rule bytes are embedded below rather than read from a sibling file.
# This script lives in a directory the invoking user can still write, so a
# separate rule file could be swapped for one with a RUN+= directive before
# udevadm trigger fires it.
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

DEST="/etc/udev/rules.d/71-corsair-hs80-battery.rules"
TMP="$(mktemp /etc/udev/rules.d/.71-corsair-hs80-battery.rules.XXXXXXXXXX)"
trap 'rm -f -- "$TMP"' EXIT

cat >"$TMP" <<'RULE'
# Corsair HS80 RGB Wireless receiver (1b1c:0a6b).
# TAG+="uaccess" lets the seated user read the vendor hidraw node the
# battery reports travel on. Named 71- so 73-seat-late.rules still applies
# the ACL. This rule does not run any program.
KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="1b1c", ATTRS{idProduct}=="0a6b", MODE="0660", GROUP="input", TAG+="uaccess"
RULE
chmod 644 "$TMP"
mv -f -T -- "$TMP" "$DEST"

DEST_LOGI="/etc/udev/rules.d/71-logitech-receiver-dpi.rules"
TMP="$(mktemp /etc/udev/rules.d/.71-logitech-receiver-dpi.rules.XXXXXXXXXX)"
cat >"$TMP" <<'RULE'
# Logitech Lightspeed receivers: the HID++ interface (1.2) only, so the DPI
# picker can reach the mouse. The DEVPATH match stops at the receiver's own
# hidraw node; it does not cover the keyboard/mouse input interfaces or the
# per-device child nodes. This rule does not run any program.
KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="046d", ATTRS{idProduct}=="c539|c53a|c53f|c547|c54d", DEVPATH=="*:1.2/0003:046D:C5??.????/hidraw/hidraw*", MODE="0660", GROUP="input", TAG+="uaccess"
RULE
chmod 644 "$TMP"
mv -f -T -- "$TMP" "$DEST_LOGI"

udevadm control --reload-rules
udevadm trigger --action=add --subsystem-match=hidraw
udevadm trigger --action=change --subsystem-match=hidraw
echo "Installed $DEST $DEST_LOGI"
