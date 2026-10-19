#!/usr/bin/bash
# Asks for the admin password, installs the HS80 and Logitech hidraw rules,
# then prints what the readers see. The bar widget polls the same readers
# afterwards. A reader that finds nothing (headset off, mouse asleep) is not
# an error here.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sudo /usr/bin/bash "$here/install-udev.sh"
echo
/usr/bin/python3 -I -S "$here/bin/hs80-battery.py" --probe || echo "headset reader exit $?"
/usr/bin/python3 -I -S "$here/bin/logi-dpi.py" || echo "mouse DPI reader exit $?"
