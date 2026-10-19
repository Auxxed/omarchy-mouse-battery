#!/usr/bin/bash
# One-time: let the seated user read the HS80's battery reports (through
# its receiver or its USB cable) and talk to the Logitech receiver for the
# DPI picker.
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
# Corsair HS80 RGB Wireless: its receiver (1b1c:0a6b), and the headset
# itself on its USB cable (0a69 switched on, 0a6a switched off and charging).
# TAG+="uaccess" lets the seated user read the vendor hidraw node the
# battery reports travel on. Named 71- so 73-seat-late.rules still applies
# the ACL. This rule does not run any program.
KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="1b1c", ATTRS{idProduct}=="0a6b|0a69|0a6a", MODE="0660", GROUP="input", TAG+="uaccess"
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
# Re-apply the rules to the nodes they cover and nothing else. A blanket
# trigger over every hidraw node re-announces unrelated devices, and a game
# running under Proton lost its Steam Controller that way. A change event is
# enough: 73-seat-late.rules grants uaccess on every action but remove.
for node in /sys/class/hidraw/hidraw*; do
  [[ -r $node/device/uevent ]] || continue
  case $(grep -m1 '^HID_ID=' "$node/device/uevent" || true) in
  HID_ID=0003:00001B1C:00000A6B | HID_ID=0003:00001B1C:00000A69 | HID_ID=0003:00001B1C:00000A6A | \
    HID_ID=0003:0000046D:0000C539 | HID_ID=0003:0000046D:0000C53A | HID_ID=0003:0000046D:0000C53F | \
    HID_ID=0003:0000046D:0000C547 | HID_ID=0003:0000046D:0000C54D)
    udevadm trigger --action=change -- "$node"
    ;;
  esac
done
echo "Installed $DEST $DEST_LOGI"
