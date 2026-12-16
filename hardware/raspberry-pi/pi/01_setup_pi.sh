#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
#
# Step P1 - run ON THE RASPBERRY PI 4 (Raspberry Pi OS Lite 64-bit, Bookworm) as root:
#   sudo hardware/raspberry-pi/pi/01_setup_pi.sh
# Installs packages, enables the serial console, SPI and the TPM overlay, creates the
# dm-verity test volume and the "robot model" file that the agent measures, and installs
# the hrot-agent service. Reboot afterwards and run 02_build_boot_images.sh.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
BOOT=/boot/firmware; CFG=$BOOT/config.txt; CMD=$BOOT/cmdline.txt

apt-get update
apt-get install -y git build-essential bc bison flex libssl-dev libgnutls28-dev device-tree-compiler \
  u-boot-tools python3-pyelftools python3-setuptools swig cmake ninja-build \
  tpm2-tools cryptsetup-bin openssl curl jq

# Hardware interfaces: UART console (for U-Boot and kernel logs), SPI + TPM overlay
cp -n "$CFG" "$CFG.hrot-orig" || true
grep -q '^enable_uart=1' "$CFG" || echo 'enable_uart=1' >> "$CFG"
grep -q '^dtparam=spi=on' "$CFG" || echo 'dtparam=spi=on' >> "$CFG"
grep -q '^dtoverlay=tpm-slb9670' "$CFG" || echo 'dtoverlay=tpm-slb9670' >> "$CFG"
cp -n "$CMD" "$CMD.hrot-orig" || true
grep -q 'console=serial0,115200' "$CMD" || sed -i 's/^/console=serial0,115200 /' "$CMD"

# Test data: a dm-verity protected volume and a model file measured at boot
install -d /var/lib/hrot /opt/robot
if [ ! -f /var/lib/hrot/verity.img ]; then
  dd if=/dev/urandom of=/var/lib/hrot/verity.img bs=1M count=64 status=none
  veritysetup format /var/lib/hrot/verity.img /var/lib/hrot/verity.hash \
    | sed -n 's/^Root hash:[[:space:]]*//p' > /var/lib/hrot/verity.roothash
fi
[ -f /opt/robot/model.bin ] || head -c 1048576 /dev/urandom > /opt/robot/model.bin
cp /opt/robot/model.bin /var/lib/hrot/model.approved

install -m 0755 "$HERE/hrot-agent.sh" /usr/local/sbin/hrot-agent.sh
install -m 0755 "$HERE/select_scenario.sh" /usr/local/sbin/hrot-select-scenario
install -m 0644 "$HERE/hrot-agent.service" /etc/systemd/system/hrot-agent.service
systemctl daemon-reload; systemctl enable hrot-agent.service
echo "P1 done. Reboot, then check: ls /dev/tpmrm0 && tpm2_getrandom 8 --hex"
