# Mouse & headset battery

An Omarchy bar widget that shows the charge of your wireless mouse and
headset, so it is obvious when either needs the charger.

```
󰍽 53%  󰋎 39%󰉁
```

- **Mice:** any mouse UPower reports (Logitech Lightspeed, Bluetooth, …).
  With several, the one with the least charge is shown.
- **Headsets:** any headset or headphones UPower reports, such as Bluetooth
  headsets.
- **Corsair HS80:** read directly over Corsair's Bragi HID protocol, because
  UPower never sees it: through the wireless receiver (`1b1c:0a6b`) or the
  headset's USB cable (`0a69` switched on, `0a6a` switched off and charging).
  While it answers it takes the headset slot.
- **DPI picker:** for Logitech mice with adjustable DPI (HID++ `0x2201` /
  `0x2202`) behind a Lightspeed receiver, plus a button that hands control
  back to the mouse's own onboard profile. With any other mouse the picker
  stays hidden.

The label turns urgent at or below the low threshold. When nothing is
reporting (mouse asleep, headset off) the widget stays on the bar as a
dimmed mouse glyph, so the panel is still one click away. On a vertical bar
each device shows its glyph over its number.

![Panel](preview.png)

## Setup

UPower devices need nothing. The HS80 and the Logitech DPI picker read raw
HID nodes, which need one udev rule each. When the widget finds one it
can't read, the panel shows **Allow access…**, which opens a terminal that
runs `setup-battery.sh`. You can also run it yourself:

```
~/.config/omarchy/plugins/auxxed.mouse-battery/setup-battery.sh
```

It asks for the admin password, installs the two rules, re-applies them to
the Corsair and Logitech receiver nodes only (never a blanket `udevadm
trigger`, which re-announces unrelated devices such as a game controller),
and prints what the readers see. The rules only grant the seated user access
to those vendor HID nodes; they run no program.

## Panel

Left-click opens:

- one row per device with a charge bar, live or "last seen at N%"
- the DPI dropdown (presets outside the mouse's range are hidden)
- Settings: low threshold, low and charged alerts, DPI presets

Settings are stored on the bar entry as `lowPercent` (1–99, default 20),
`notifyLow`, `notifyFull` and `dpiPresets`.

## Alerts

- **Low:** once per discharge, when a device off the charger reaches the
  threshold. It re-arms when the device charges or climbs 5% above it.
- **Charged:** once, when a device that was seen charging reaches full. A
  device that was already full when the shell started stays quiet.

## How it polls

On a multi-monitor bar only the first widget instance runs the readers and
copies results to the others. UPower devices cost nothing. The HS80 is read
every 30 s while it answers; once it has been off for three reads that
drops to every 2 minutes, and opening the panel reads at once.

The readers are argv-only, stdlib-only Python run with `-I -S` and an empty
environment. They never probe empty receiver slots: on a Lightspeed
receiver that makes the kernel re-enumerate every paired device.

## Development

```
python3 -I tests/test_readers.py    # both readers against fake HID devices
python3 -I tests/test_hardening.py  # plain-text QML, argv-only processes
node tests/test_logic.js            # the widget's decisions (Logic.js)
```

QML changes need `omarchy-restart-shell`; the readers are re-run fresh on
every poll. CI runs all three on every push.

## License

MIT
