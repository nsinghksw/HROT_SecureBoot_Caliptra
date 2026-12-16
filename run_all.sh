#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# Rebuilds every artefact and reruns all experiments, then regenerates data/processed.
# Each experiment is resumable; on a machine without per-command time limits it simply
# runs to completion. Tools: setup/install_tools.sh, then `source setup/env.sh`.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd); W=${HROT_WORK:-$HOME/hrot-work}; RAW=$ROOT/data/raw
mkdir -p "$W" "$RAW"
until "$ROOT/experiments/e1_caliptra_rom/build.sh" "$W/caliptra-sw" | grep -q built; do :; done
"$ROOT/experiments/e1_caliptra_rom/run.sh" "$W/caliptra-sw" "$RAW/e1_caliptra_rom_results.csv" 1000000
"$ROOT/experiments/e2_host_boot_chain/run.sh" "$W/e2" "$RAW" build
"$ROOT/experiments/e2_host_boot_chain/run.sh" "$W/e2" "$RAW" run 20 1000000
E3_WORK=$W/e3 "$ROOT/experiments/e3_tpm_attestation/run.sh" "$RAW" 30 1000000
"$ROOT/experiments/e4_spdm/run.sh" "$W/spdm-emu" "$RAW" build
E4_WORK=$W/e4 "$ROOT/experiments/e4_spdm/run.sh" "$W/spdm-emu" "$RAW" run 30 1000000
"$ROOT/experiments/e5_pqc_benchmarks/run.sh" "$W/e5" "$RAW/e5" build
for i in 1 2 3; do "$ROOT/experiments/e5_pqc_benchmarks/run.sh" "$W/e5" "$RAW/e5" bench 3; done
python3 "$ROOT/analysis/summarize.py" "$ROOT"
