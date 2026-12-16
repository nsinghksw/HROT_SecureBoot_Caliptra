#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# Fetches chipsalliance/caliptra-sw at the commit used for the paper and builds the ROM
# integration-test binary (the firmware images are built on demand when tests run).
# Usage: build.sh <dest dir>     (re-run until it reports "built"; cargo resumes)
set -euo pipefail
DEST=${1:?dest dir}; COMMIT=916e8528f13512f8194c2b4c8348da0038d49b9e
export PATH="$HOME/.cargo/bin:$PATH" RUSTUP_TOOLCHAIN=1.96
if [ ! -f "$DEST/Cargo.toml" ]; then
  git init -q "$DEST"; git -C "$DEST" fetch -q --depth 1 https://github.com/chipsalliance/caliptra-sw "$COMMIT"
  git -C "$DEST" checkout -q FETCH_HEAD
fi
cd "$DEST"; cargo test -p caliptra-rom --test rom_integration_tests --no-run && echo built
