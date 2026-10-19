# Mouse & headset battery

An Omarchy bar widget that shows the charge of a wireless mouse and a
Corsair HS80 headset, so it is obvious when either needs the charger.

```
󰍽 53%  󰋎 39%󰉁
```

- **Mouse:** any mouse UPower reports (Logitech Lightspeed, Bluetooth, …).
- **HS80 headset:** read directly over Corsair's Bragi HID protocol, through
  the wireless receiver (`1b1c:0a6b`) or the headset's USB cable
  (`0a69` switched on, `0a6a` switched off and charging). UPower never sees
  this headset.
- **DPI picker:** for Logitech mice with adjustable DPI (HID++ `0x2201` /
  `0x2202`), plus a button to hand control back to the mouse's own onboard
  profile.

The label turns urgent at or below the low threshold. When nothing is
reporting (mouse asleep, headset off) the widget stays on the bar as a
dimmed mouse glyph, so the panel is still one click away.

## Setup

The headset and the Logitech receiver need one udev rule so the seated user
can read them:

```
~/.config/omarchy/plugins/auxxed.mouse-battery/setup-battery.sh
```

It asks for the admin password, installs the two rules, re-applies them to
the Corsair and Logitech receiver nodes only (never a blanket `udevadm
trigger`, which re-announces unrelated devices such as a game controller),
and prints what the readers see.

## Panel

Left-click opens:

- one row per device with a charge bar, live or "last seen at N%"
- the DPI dropdown (presets outside the mouse's range are hidden)
- Settings: low threshold, low and charged alerts, DPI presets

Settings are stored on the bar entry as `lowPercent` (1–99, default 20),
`notifyLow`, `notifyFull` and `dpiPresets`.

## How it polls

On a multi-monitor bar only the first widget instance runs the readers and
copies results to the others. The headset is read every 30 s while it
answers; once it has been off for three reads that drops to every 2
minutes (5 when there is no receiver at all), and opening the panel reads at
once. The mouse comes from UPower and costs nothing.

The readers are argv-only, stdlib-only Python run with `-I -S` and an empty
environment. They never probe empty receiver slots: on a Lightspeed
receiver that makes the kernel re-enumerate every paired device.

## License

MIT
