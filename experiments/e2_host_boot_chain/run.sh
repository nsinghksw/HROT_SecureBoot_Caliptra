#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# E2: Host boot-chain enforcement under emulation.
#   Part A - U-Boot (v2026.10, qemu_arm64) verifies a signed FIT image before handoff.
#            The public key is placed in U-Boot's control device tree with required="conf".
#            Legacy (unsigned uImage) booting is compiled out.
#   Part B - dm-verity hash-tree verification of a root-filesystem image (veritysetup).
#
# Part A scenarios (each run boots QEMU once; verdict comes from the UART log)
#   good            signed FIT, approved key                           -> expect boot
#   tampered        one byte of the kernel changed after signing       -> expect reject
#   wrong_key       FIT signed with a key that is not provisioned      -> expect reject
#   unsigned        FIT without any signature                          -> expect reject
#   legacy_uimage   legacy uImage (no signature support)               -> expect reject
#   anchor_removed  control DT without the key, unsigned FIT           -> boots (shows the
#                   trust anchor itself must be protected; not a pass/fail of U-Boot)
# Part B scenarios (per trial, random block chosen)
#   verity_good, verity_block_tamper, verity_wrong_root_hash
#
# Usage: run.sh <work dir> <out dir> [build|run] [trials] [time budget s]
set -u
WORK=${1:?work}; OUT=${2:?out}; STEP=${3:-run}; N=${4:-20}; BUDGET=${5:-150}
HERE=$(cd "$(dirname "$0")" && pwd)
UBOOT_TAG=v2026.10
CROSS=${CROSS_COMPILE:-aarch64-linux-gnu-}
mkdir -p "$WORK" "$OUT"; cd "$WORK"

if [ "$STEP" = build ]; then
  set -e
  [ -f u-boot/Makefile ] || git -c advice.detachedHead=false clone -q --depth 1 -b "$UBOOT_TAG" https://github.com/u-boot/u-boot
  cd u-boot
  make -s qemu_arm64_defconfig CROSS_COMPILE=$CROSS
  scripts/kconfig/merge_config.sh -m .config "$HERE/uboot.fragment" >/dev/null
  make -s olddefconfig CROSS_COMPILE=$CROSS
  make -s -j"$(nproc)" CROSS_COMPILE=$CROSS
  cd ..
  ${CROSS}gcc -nostdlib -static -Ttext=0 -o payload.elf "$HERE/payload.S"
  ${CROSS}objcopy -O binary payload.elf payload.bin
  echo built; exit 0
fi

MKIMAGE=$WORK/u-boot/tools/mkimage
QEMU="qemu-system-aarch64 -machine virt -cpu cortex-a57 -m 512M -nographic -no-reboot -nic none ${QEMU_DATA_DIR:+-L $QEMU_DATA_DIR}"
CSV=$OUT/e2_boot_results.csv
[ -s "$CSV" ] || echo "scenario,trial,expected,observed,detail,utc_time" > "$CSV"
START=$(date +%s)

prep() { # one-time artefacts: keys, device trees, images
  [ -f prep.done ] && return 0
  mkdir -p keys attacker
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out keys/dev.key 2>/dev/null
  openssl req -batch -new -x509 -key keys/dev.key -out keys/dev.crt -days 3650 -subj /CN=release 2>/dev/null
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out attacker/dev.key 2>/dev/null
  openssl req -batch -new -x509 -key attacker/dev.key -out attacker/dev.crt -days 3650 -subj /CN=release 2>/dev/null
  $QEMU -machine dumpdtb=virt.dtb >/dev/null 2>&1
  its() { # $1 kernel file, $2 signed(yes/no)
    local sig=""; [ "$2" = yes ] && sig='signature-1 { algo = "sha256,rsa2048"; key-name-hint = "dev"; sign-images = "kernel", "fdt"; };'
    cat <<EOF
/dts-v1/;
/ { description = "HRoT test image"; #address-cells = <1>;
  images {
    kernel { data = /incbin/("$1"); type = "kernel"; arch = "arm64"; os = "linux";
             compression = "none"; load = <0x40400000>; entry = <0x40400000>;
             hash-1 { algo = "sha256"; }; };
    fdt { data = /incbin/("virt.dtb"); type = "flat_dt"; arch = "arm64"; compression = "none";
          hash-1 { algo = "sha256"; }; };
  };
  configurations { default = "conf-1";
    conf-1 { kernel = "kernel"; fdt = "fdt"; $sig }; };
};
EOF
  }
  its payload.bin yes > signed.its; its payload.bin no > unsigned.its
  $MKIMAGE -f signed.its good.itb >/dev/null
  cp virt.dtb control_with_key.dtb
  $MKIMAGE -F -k keys -K control_with_key.dtb -r good.itb >/dev/null   # sign + provision key (required)
  $MKIMAGE -f signed.its wrong_key.itb >/dev/null; $MKIMAGE -F -k attacker wrong_key.itb >/dev/null
  $MKIMAGE -f unsigned.its unsigned.itb >/dev/null
  $MKIMAGE -A arm64 -O linux -T kernel -C none -a 0x40400000 -e 0x40400000 -d payload.bin legacy.uimg >/dev/null
  # tampered: flip one byte inside the kernel payload (after the image header) in the signed FIT
  python3 - <<'PY'
d=bytearray(open('good.itb','rb').read()); p=open('payload.bin','rb').read()
i=d.find(p); assert i>0, 'payload not found in FIT'
d[i+0x48]^=0x01; open('tampered.itb','wb').write(d)
PY
  for f in virt.dtb good.itb control_with_key.dtb wrong_key.itb unsigned.itb legacy.uimg tampered.itb; do
    [ -s "$f" ] || { echo "prep failed: $f missing" >&2; exit 2; }; done
  touch prep.done; }

boot() { # $1 image, $2 control dtb -> prints observed,detail
  local log; log=$(timeout 30 $QEMU -bios u-boot/u-boot.bin -dtb "$2" \
      -device loader,file="$1",addr=0x50000000,force-raw=on 2>&1 | tr -d '\r')
  echo "$log" > "last_boot.log"
  if echo "$log" | grep -q HROT_KERNEL_REACHED; then echo "boot,payload_reached"; return; fi
  local why; why=$(echo "$log" | grep -m1 -E "Bad Data Hash|Verification failed|signature|Wrong Image|Unknown image format|Bad FIT|ERROR|Failed" | tr ',' ';' | head -c 120)
  echo "reject,${why:-no_handoff}"; }

prep
for t in $(seq 1 "$N"); do
  for s in good tampered wrong_key unsigned legacy_uimage anchor_removed verity_good verity_block_tamper verity_wrong_root_hash; do
    grep -q "^$s,$t," "$CSV" && continue
    [ $(( $(date +%s) - START )) -ge "$BUDGET" ] && { echo "budget reached"; exit 0; }
    case $s in
      good)           exp=boot;   r=$(boot good.itb control_with_key.dtb) ;;
      tampered)       exp=reject; r=$(boot tampered.itb control_with_key.dtb) ;;
      wrong_key)      exp=reject; r=$(boot wrong_key.itb control_with_key.dtb) ;;
      unsigned)       exp=reject; r=$(boot unsigned.itb control_with_key.dtb) ;;
      legacy_uimage)  exp=reject; r=$(boot legacy.uimg control_with_key.dtb) ;;
      anchor_removed) exp=boot;   r=$(boot unsigned.itb virt.dtb) ;;
      verity_*)
        exp=reject; [ $s = verity_good ] && exp=accept
        rm -f rootfs.img hash.img; head -c $((16*1024*1024)) /dev/urandom > rootfs.img
        root=$(veritysetup format rootfs.img hash.img 2>/dev/null | sed -n 's/^Root hash:[[:space:]]*//p')
        blk=$(( RANDOM % 4096 ))
        case $s in
          verity_block_tamper) printf '\xff' | dd of=rootfs.img bs=1 seek=$(( blk*4096 + RANDOM % 4096 )) conv=notrunc 2>/dev/null ;;
          verity_wrong_root_hash) root=$(openssl rand -hex 32) ;;
        esac
        det=verify_failed; [ $s = verity_block_tamper ] && det="verify_failed_tampered_block_${blk}"
        if veritysetup verify rootfs.img hash.img "$root" >/dev/null 2>&1; then r="accept,verify_ok"; else r="reject,$det"; fi ;;
    esac
    if [ $s = good ] && [ "${r%%,*}" != boot ]; then echo "harness error: good image did not boot; see $WORK/last_boot.log" >&2; exit 3; fi
    if [ $s = verity_good ] && [ "${r%%,*}" != accept ]; then echo "harness error: verity_good rejected" >&2; exit 3; fi
    [ "$t" = 1 ] && case $s in verity_*) ;; *) mkdir -p "$OUT/e2_logs"; cp last_boot.log "$OUT/e2_logs/$s.uart.log";; esac
    echo "$s,$t,$exp,$r,$(date -u +%FT%TZ)" >> "$CSV"
  done
done
echo "rows: $(( $(wc -l < "$CSV") - 1 ))"
