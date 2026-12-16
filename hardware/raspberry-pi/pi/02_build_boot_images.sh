#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
#
# Step P2 - run ON THE PI as root, after 01_setup_pi.sh and a reboot (Pi still booting its
# normal kernel directly):   sudo hardware/raspberry-pi/pi/02_build_boot_images.sh
#
# Builds U-Boot v2026.10 natively, creates the release key and an attacker key, packs the
# running kernel, initramfs and live device tree into signed FIT images, creates the
# negative-test images, provisions the public key (required = "conf") into the firmware
# device tree, and switches the Pi to boot through U-Boot.
#
# Boot flow afterwards (compiled into U-Boot):
#   load test.itb -> verify -> boot with hrot.image=test
#   on any failure: print HROT_TEST_REJECTED, load good.itb -> verify -> boot with hrot.image=recovery
# Recovery: on any PC, put the SD card in and copy config.txt.hrot-orig over config.txt.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
BOOT=/boot/firmware; W=/var/lib/hrot/build; IMG=/var/lib/hrot/images
UBOOT_TAG=v2026.10
DTB=$BOOT/bcm2711-rpi-4-b.dtb
FIT_ADDR=0x10000000
mkdir -p "$W" "$IMG"; cd "$W"
grep -q '^kernel=u-boot.bin' "$BOOT/config.txt" && { echo "already switched to U-Boot; restore config.txt.hrot-orig first to rebuild"; exit 1; }

# --- inputs taken from the system as it boots today
CMDLINE="$(tr -d '\n' < "$BOOT/cmdline.txt")"
cp "$BOOT/kernel8.img" kernel.raw
if [ "$(head -c2 kernel.raw | od -An -tx1 | tr -d ' ')" = 1f8b ]; then gunzip -c kernel.raw > Image; else cp kernel.raw Image; fi
INITRD=""; [ -f "$BOOT/initramfs8" ] && INITRD="$BOOT/initramfs8"
dtc -q -I fs -O dtb -o live.dtb /proc/device-tree     # live DT with the TPM/UART/SPI overlays applied

# --- U-Boot
[ -f u-boot/Makefile ] || git -c advice.detachedHead=false clone -q --depth 1 -b "$UBOOT_TAG" https://github.com/u-boot/u-boot
cd u-boot
make -s rpi_arm64_defconfig
cp "$HERE/uboot-rpi.fragment" /tmp/hrot.fragment
BC="setenv bootargs $CMDLINE hrot.image=test; if load mmc 0:1 $FIT_ADDR test.itb; then bootm $FIT_ADDR#conf-1; fi; echo HROT_TEST_REJECTED; setenv bootargs $CMDLINE hrot.image=recovery; load mmc 0:1 $FIT_ADDR good.itb; bootm $FIT_ADDR#conf-1; echo HROT_NO_BOOTABLE_IMAGE"
printf 'CONFIG_BOOTCOMMAND="%s"\n' "$BC" >> /tmp/hrot.fragment
scripts/kconfig/merge_config.sh -m .config /tmp/hrot.fragment >/dev/null
make -s olddefconfig
make -s -j"$(nproc)"
cd ..
MKIMAGE=$W/u-boot/tools/mkimage

# --- keys
mkdir -p keys attacker
[ -f keys/dev.key ] || { openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out keys/dev.key
  openssl req -batch -new -x509 -key keys/dev.key -out keys/dev.crt -days 3650 -subj /CN=release; }
[ -f attacker/dev.key ] || { openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out attacker/dev.key
  openssl req -batch -new -x509 -key attacker/dev.key -out attacker/dev.crt -days 3650 -subj /CN=release; }

its() { # $1 description, $2 signed yes/no
  local rd="" rdref="" sig=""
  [ -n "$INITRD" ] && { rd="ramdisk { data = /incbin/(\"$INITRD\"); type = \"ramdisk\"; arch = \"arm64\"; os = \"linux\"; compression = \"none\"; hash-1 { algo = \"sha256\"; }; };"; rdref='ramdisk = "ramdisk";'; }
  [ "$2" = yes ] && sig="signature-1 { algo = \"sha256,rsa2048\"; key-name-hint = \"dev\"; sign-images = \"kernel\", \"fdt\"$( [ -n "$INITRD" ] && echo ', "ramdisk"'); };"
  cat <<EOF
/dts-v1/;
/ { description = "$1"; #address-cells = <1>;
  images {
    kernel { data = /incbin/("Image"); type = "kernel"; arch = "arm64"; os = "linux"; compression = "none";
             load = <0x00200000>; entry = <0x00200000>; hash-1 { algo = "sha256"; }; };
    fdt { data = /incbin/("live.dtb"); type = "flat_dt"; arch = "arm64"; compression = "none"; hash-1 { algo = "sha256"; }; };
    $rd
  };
  configurations { default = "conf-1"; conf-1 { kernel = "kernel"; fdt = "fdt"; $rdref $sig }; };
};
EOF
}
its "release A" yes > good.its; its "release B" yes > good2.its; its "unsigned" no > unsigned.its
$MKIMAGE -f good.its "$IMG/good.itb" >/dev/null
cp "$DTB" "$IMG/dtb.nokey"                       # firmware DT as shipped (no key) - for anchor_removed
cp "$DTB" "$IMG/dtb.withkey"
$MKIMAGE -F -k keys -K "$IMG/dtb.withkey" -r "$IMG/good.itb" >/dev/null
$MKIMAGE -f good2.its "$IMG/good2.itb" >/dev/null; $MKIMAGE -F -k keys "$IMG/good2.itb" >/dev/null
$MKIMAGE -f good.its "$IMG/wrong_key.itb" >/dev/null; $MKIMAGE -F -k attacker "$IMG/wrong_key.itb" >/dev/null
$MKIMAGE -f unsigned.its "$IMG/unsigned.itb" >/dev/null
$MKIMAGE -A arm64 -O linux -T kernel -C none -a 0x00200000 -e 0x00200000 -d Image "$IMG/legacy_uimage.itb" >/dev/null
python3 - "$IMG/good.itb" Image "$IMG/tampered.itb" <<'PY'
import sys
d = bytearray(open(sys.argv[1], 'rb').read()); k = open(sys.argv[2], 'rb').read(4096)
i = d.find(k); assert i > 0, 'kernel not found in FIT'
d[i + 0x1000 + 17] ^= 0x01; open(sys.argv[3], 'wb').write(d)
PY
sha256sum "$IMG"/*.itb > "$IMG/SHA256SUMS"

# --- install and switch to U-Boot
cp u-boot/u-boot.bin "$BOOT/u-boot.bin"
cp "$IMG/good.itb" "$BOOT/good.itb"; cp "$IMG/good.itb" "$BOOT/test.itb"
cp "$IMG/dtb.withkey" "$DTB"
cp "$BOOT/config.txt" "$BOOT/config.txt.hrot-direct"
sed -i '/^kernel=/d;/^arm_64bit=/d' "$BOOT/config.txt"
printf 'arm_64bit=1\nkernel=u-boot.bin\n' >> "$BOOT/config.txt"
cp "$BOOT/config.txt" "$BOOT/config.txt.hrot-uboot"
sync
echo "P2 done. Reboot and watch the serial console: U-Boot banner, then 'HROT_READY image=test'."
