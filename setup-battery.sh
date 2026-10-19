#!/usr/bin/bash
# Asks for the admin password, installs the HS80 hidraw rule, then prints
# the headset reading. The bar widget polls the same reader afterwards.
set -euo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sudo /usr/bin/bash "$here/install-udev.sh"
echo
/usr/bin/python3 -I -S "$here/bin/hs80-battery.py" --probe | /usr/bin/tee /tmp/hs80-probe.txt
/usr/bin/python3 -I -S "$here/bin/logi-dpi.py"
