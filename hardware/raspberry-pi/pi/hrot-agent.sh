#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
#
# Runs once per boot on the Pi (hrot-agent.service):
#  1. measures the boot artefacts and the robot model file into TPM PCR 23 (application PCR;
#     the Pi firmware does not measure into a TPM, so the agent does this early in user space)
#  2. opens the dm-verity test volume through the kernel device mapper and reads it fully
#  3. prints one line "HROT_READY ..." to the kernel log (visible on the serial console),
#     which the host uses as the end-of-boot marker and as the per-boot record.
set -u
BOOT=/boot/firmware
IMG=$(sed -n 's/.*hrot\.image=\([a-z]*\).*/\1/p' /proc/cmdline); IMG=${IMG:-direct}
PCR=23
tpm=no; [ -e /dev/tpmrm0 ] && tpm=yes
export TPM2TOOLS_TCTI=device:/dev/tpmrm0
measured=0
if [ $tpm = yes ]; then
  # PCR 23 is an application PCR; reset it so a warm reboot (TPM not reset) starts clean.
  tpm2_pcrreset $PCR >/dev/null 2>&1
  for f in "$BOOT/u-boot.bin" "$BOOT/good.itb" "$BOOT/test.itb" "$BOOT/config.txt" /opt/robot/model.bin; do
    [ -f "$f" ] || continue
    tpm2_pcrextend "$PCR:sha256=$(sha256sum "$f" | cut -d' ' -f1)" && measured=$((measured+1))
  done
fi
verity=fail
if veritysetup open /var/lib/hrot/verity.img hrotv /var/lib/hrot/verity.hash "$(cat /var/lib/hrot/verity.roothash)" 2>/dev/null; then
  if dd if=/dev/mapper/hrotv of=/dev/null bs=1M status=none 2>/dev/null; then verity=ok; else verity=io_error; fi
  veritysetup close hrotv 2>/dev/null
fi
up=$(cut -d' ' -f1 /proc/uptime)
tsha=$(sha256sum "$BOOT/test.itb" 2>/dev/null | cut -c1-12)
echo "HROT_READY image=$IMG tpm=$tpm measured=$measured verity=$verity test_itb=${tsha:-none} uptime_s=$up" > /dev/kmsg
