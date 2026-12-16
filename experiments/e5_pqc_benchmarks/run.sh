#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# E5: Signature-verification cost of the algorithms in the post-quantum migration profile,
# measured on the machine that runs this script (CPU recorded in the output).
#   - ECDSA P-384 (classical baseline)      : OpenSSL `speed`
#   - ML-DSA-44/65/87 (FIPS 204)            : liboqs speed_sig
#   - LMS SHA-256 H10/W4, H10/W8 (SP 800-208): liboqs speed_sig_stfl
# These are host-CPU numbers. They are NOT Caliptra hardware timings.
#
# Usage: run.sh <work dir> <out dir> [build|bench] [seconds per algorithm]
set -euo pipefail
WORK=${1:?work dir}; OUT=${2:?out dir}; STEP=${3:-build}; SECS=${4:-3}
LIBOQS_COMMIT=f555bd2b075660cd4699fcadce738ad4d543bb7d
mkdir -p "$WORK" "$OUT"; cd "$WORK"
if [ "$STEP" = build ]; then
  if [ ! -f liboqs/CMakeLists.txt ]; then
    rm -rf liboqs; git init -q liboqs
    git -C liboqs fetch -q --depth 1 https://github.com/open-quantum-safe/liboqs "$LIBOQS_COMMIT"
    git -C liboqs checkout -q FETCH_HEAD
  fi
  cmake -S liboqs -B liboqs/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DOQS_USE_OPENSSL=OFF -DOQS_DIST_BUILD=OFF -DOQS_BUILD_ONLY_LIB=OFF \
    -DOQS_ENABLE_SIG_STFL_LMS=ON -DOQS_HAZARDOUS_EXPERIMENTAL_ENABLE_SIG_STFL_KEY_SIG_GEN=ON \
    -DOQS_MINIMAL_BUILD="SIG_ml_dsa_44;SIG_ml_dsa_65;SIG_ml_dsa_87;SIG_STFL_lms_sha256_h10_w4;SIG_STFL_lms_sha256_h10_w8" >/dev/null
  ninja -C liboqs/build speed_sig speed_sig_stfl
  exit 0
fi
TS=$(date -u +%Y%m%dT%H%M%SZ)
{ echo "utc=$TS"; echo "liboqs_commit=$LIBOQS_COMMIT"; openssl version; uname -srm;
  grep -m1 "model name" /proc/cpuinfo; echo "cpus=$(nproc)"; . /etc/os-release; echo "os=$PRETTY_NAME";
  if command -v systemd-detect-virt >/dev/null; then echo "virt=$(systemd-detect-virt 2>/dev/null || true)"; fi; } > "$OUT/e5_environment_$TS.txt"
openssl speed -seconds "$SECS" ecdsap384 > "$OUT/e5_openssl_ecdsap384_$TS.txt" 2>&1
./liboqs/build/tests/speed_sig --duration "$SECS" ML-DSA-44 > "$OUT/e5_liboqs_mldsa44_$TS.txt" 2>&1
./liboqs/build/tests/speed_sig --duration "$SECS" ML-DSA-65 > "$OUT/e5_liboqs_mldsa65_$TS.txt" 2>&1
./liboqs/build/tests/speed_sig --duration "$SECS" ML-DSA-87 > "$OUT/e5_liboqs_mldsa87_$TS.txt" 2>&1
for a in LMS_SHA256_H10_W4 LMS_SHA256_H10_W8; do
  ./liboqs/build/tests/speed_sig_stfl --duration "$SECS" "$a" > "$OUT/e5_liboqs_${a,,}_$TS.txt" 2>&1 || echo "speed_sig_stfl $a rc=$?" >> "$OUT/e5_environment_$TS.txt"
done
echo "raw outputs written to $OUT (run id $TS)"
