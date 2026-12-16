#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# Installs every tool the experiments need, WITHOUT root, into a user-owned prefix.
# Tested on Ubuntu 22.04 (x86_64). On a machine where you have sudo you can instead run:
#   sudo apt-get install qemu-system-arm qemu-utils swtpm swtpm-tools tpm2-tools \
#     u-boot-tools device-tree-compiler gcc-aarch64-linux-gnu cmake ninja-build flex bison \
#     autoconf help2man libssl-dev bc cpio busybox-static cryptsetup-bin
# and install Rust with rustup (see below).
#
# Usage: setup/install_tools.sh [prefix]   (default prefix: $HOME/hrot-tools)
set -euo pipefail
PREFIX=${1:-$HOME/hrot-tools}
APTDIR=$PREFIX/apt; SYSROOT=$PREFIX/sysroot
mkdir -p "$APTDIR"/{lists/partial,cache/archives/partial,etc} "$SYSROOT"
. /etc/os-release
cat > "$APTDIR/etc/sources.list" <<EOF
deb http://archive.ubuntu.com/ubuntu ${VERSION_CODENAME} main restricted universe
deb http://archive.ubuntu.com/ubuntu ${VERSION_CODENAME}-updates main restricted universe
deb http://security.ubuntu.com/ubuntu ${VERSION_CODENAME}-security main restricted universe
EOF
cat > "$APTDIR/apt.conf" <<EOF
Dir::State::Lists "$APTDIR/lists";
Dir::Cache "$APTDIR/cache";
Dir::Etc::SourceList "$APTDIR/etc/sources.list";
Dir::Etc::SourceParts "$APTDIR/etc";
Debug::NoLocking "1";
APT::Sandbox::User "$(id -un)";
Acquire::Languages "none";
Acquire::IndexTargets::deb::CNF::DefaultEnabled "false";
EOF
export APT_CONFIG=$APTDIR/apt.conf
apt-get update -q
apt-get -y -q -d install qemu-system-arm qemu-utils swtpm swtpm-tools tpm2-tools \
  u-boot-tools device-tree-compiler gcc-aarch64-linux-gnu cmake ninja-build flex bison \
  autoconf help2man libssl-dev bc cpio busybox-static libfl-dev cryptsetup-bin m4 python3-pyelftools
for d in "$APTDIR"/cache/archives/*.deb; do dpkg -x "$d" "$SYSROOT"; done
ls "$APTDIR"/cache/archives/*.deb | xargs -n1 basename > "$PREFIX/packages.txt"

# Rust (pinned to the toolchain caliptra-sw declares) + RISC-V target
export RUSTUP_HOME=${RUSTUP_HOME:-$HOME/.rustup} CARGO_HOME=${CARGO_HOME:-$HOME/.cargo}
if ! command -v "$CARGO_HOME/bin/rustup" >/dev/null; then
  curl -sSf https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init -o /tmp/rustup-init
  chmod +x /tmp/rustup-init; /tmp/rustup-init -y --profile minimal --no-modify-path --default-toolchain 1.96
fi
"$CARGO_HOME/bin/rustup" target add --toolchain 1.96 riscv32imc-unknown-none-elf
echo "Tools installed in $PREFIX. Run: source setup/env.sh $PREFIX"
