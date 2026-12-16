# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# Source this file: source setup/env.sh [prefix]
# Puts the user-space tools from install_tools.sh on PATH.
HROT_PREFIX=${1:-${HROT_PREFIX:-$HOME/hrot-tools}}
S=$HROT_PREFIX/sysroot
export PATH="$S/usr/bin:$S/usr/sbin:$S/sbin:$HOME/.cargo/bin:$PATH"
export LD_LIBRARY_PATH="$S/usr/lib/x86_64-linux-gnu:$S/lib/x86_64-linux-gnu:$S/usr/lib/x86_64-linux-gnu/swtpm${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export HROT_PREFIX
# qemu firmware/data files
export QEMU_DATA_DIR="$S/usr/share/qemu"
# headers/libraries of the user-space packages, for building host tools (e.g. U-Boot mkimage)
export CPATH="$S/usr/include:$S/usr/include/x86_64-linux-gnu${CPATH:+:$CPATH}"
export LIBRARY_PATH="$S/usr/lib/x86_64-linux-gnu${LIBRARY_PATH:+:$LIBRARY_PATH}"
export BISON_PKGDATADIR="$S/usr/share/bison"
export M4="$S/usr/bin/m4"
