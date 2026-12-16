#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
#
# Installed on the Pi as /usr/local/sbin/hrot-select-scenario. Called by the host (over ssh)
# before each power cycle. Prepares the boot partition for the next boot:
#   good | tampered | wrong_key | unsigned | legacy_uimage   -> test.itb = that image
#   anchor_removed  -> firmware DT without the key, test.itb = unsigned image
#   baseline        -> boot the kernel directly (no U-Boot) for the timing baseline
#   update_inplace  -> start overwriting test.itb in place with good2.itb (power-loss test)
#   update_atomic   -> write good2.itb to a temp file, fsync, rename over test.itb (power-loss test)
#   reset           -> back to the normal configuration (test.itb = good.itb, key present, U-Boot)
set -eu
S=${1:?scenario}; BOOT=/boot/firmware; IMG=/var/lib/hrot/images; DTB=$BOOT/bcm2711-rpi-4-b.dtb
normal() { cp "$BOOT/config.txt.hrot-uboot" "$BOOT/config.txt"; cp "$IMG/dtb.withkey" "$DTB"; }
case $S in
  reset|good)                   normal; cp "$IMG/good.itb" "$BOOT/test.itb" ;;
  tampered|wrong_key|unsigned|legacy_uimage) normal; cp "$IMG/$S.itb" "$BOOT/test.itb" ;;
  anchor_removed)               normal; cp "$IMG/dtb.nokey" "$DTB"; cp "$IMG/unsigned.itb" "$BOOT/test.itb" ;;
  baseline)                     cp "$BOOT/config.txt.hrot-direct" "$BOOT/config.txt"; cp "$IMG/dtb.withkey" "$DTB" ;;
  update_inplace)               normal; sync; nohup dd if="$IMG/good2.itb" of="$BOOT/test.itb" bs=64k conv=notrunc oflag=direct status=none >/dev/null 2>&1 & ;;
  update_atomic)                normal; sync; nohup sh -c "cp '$IMG/good2.itb' '$BOOT/test.itb.new' && sync '$BOOT/test.itb.new' && mv '$BOOT/test.itb.new' '$BOOT/test.itb' && sync" >/dev/null 2>&1 & ;;
  *) echo "unknown scenario $S" >&2; exit 2 ;;
esac
case $S in update_*) ;; *) sync ;; esac
echo "scenario $S ready"
