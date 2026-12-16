#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# E1: Caliptra ROM firmware-image validation on the official Caliptra sw-emulator.
# Runs each selected integration test of chipsalliance/caliptra-sw in isolation and
# records the outcome. Resumable: tests already present in the results CSV are skipped.
# Usage: run.sh <caliptra-sw dir> <results.csv> [time budget seconds]
set -u
SRC=${1:?caliptra-sw dir}; OUT=${2:?results csv}; BUDGET=${3:-160}
export RUSTUP_TOOLCHAIN=${RUSTUP_TOOLCHAIN:-1.96}
export PATH="$HOME/.cargo/bin:$PATH"
command -v rustc >/dev/null || { echo "rustc not on PATH" >&2; exit 2; }
cd "$SRC"
BIN=$(ls -t target/debug/deps/rom_integration_tests-* | grep -v '\.d$' | head -1)
[ -s "$OUT" ] || echo "test,result,wall_seconds,utc_time" > "$OUT"
LOGDIR=$(dirname "$OUT")/e1_logs; mkdir -p "$LOGDIR"
START=$(date +%s)
"$BIN" --list 2>/dev/null | sed -n 's/: test$//p' | grep -E "${E1_FILTER:-^(test_image_validation|test_ecdsa_verify|test_mldsa_verify)::}" | while read -r T; do
  grep -q "^$T," "$OUT" && continue
  [ $(( $(date +%s) - START )) -ge "$BUDGET" ] && break
  REM=$(( BUDGET + 10 - ($(date +%s) - START) ))
  t0=$(date +%s.%N)
  timeout $REM "$BIN" "$T" --exact --test-threads 1 > "$LOGDIR/${T//::/__}.log" 2>&1
  rc=$?
  t1=$(date +%s.%N)
  case $rc in 0) r=pass;; 124) r=timeout;; *) r=fail;; esac
  [ $rc -eq 124 ] && continue   # do not record interrupted runs; retried next call
  # firmware build/toolchain errors are environment problems, not test outcomes: stop
  if grep -q "exited with status code" "$LOGDIR/${T//::/__}.log" && grep -q "cargo\" CommandArgs" "$LOGDIR/${T//::/__}.log"; then echo "build error in $T; see log" >&2; exit 3; fi
  printf '%s,%s,%.2f,%s\n' "$T" "$r" "$(echo "$t1 - $t0" | bc)" "$(date -u +%FT%TZ)" >> "$OUT"
done
echo "recorded: $(($(wc -l < "$OUT")-1))"
