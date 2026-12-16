# HROT_SecureBoot_Caliptra

Supplementary scripts and data for the paper

> **A Hardware Root-of-Trust Architecture for Secure Boot using FPGA-Hosted Caliptra with a Post-Quantum Migration Profile**
> Nishant Singh, Raj Kumar, Sanidhya Singh

The repository contains everything needed to reproduce the experimental validation reported in
the paper: tool installation, five experiments, the raw logs they produced, and the script that
turns those logs into the paper's tables.

## Scope of the evaluation

The experiments exercise each enforcement and appraisal function of the architecture with the
real reference software for that function, on emulated or simulated hardware:

| ID | What is evaluated | Software under test | Platform |
|----|-------------------|---------------------|----------|
| E1 | Caliptra ROM firmware-image validation (signatures, key revocation, digests, SVN anti-rollback, layout) | `chipsalliance/caliptra-sw` ROM and its official integration tests | Caliptra software emulator |
| E2 | Host boot-chain enforcement: signed FIT with a required key; dm-verity root-filesystem integrity | U-Boot v2026.10 (`qemu_arm64`), `veritysetup` | QEMU `virt` (Cortex-A57) |
| E3 | Measured boot and remote appraisal (fresh nonce, AK binding, reference values) | swtpm + tpm2-tools | Software TPM 2.0 |
| E4 | SPDM 1.3 device authentication and signed measurements (ECDSA P-384 / SHA-384) | DMTF `spdm-emu` / `libspdm` (mbedtls) | Two local processes |
| E5 | Signature-verification cost of the migration profile (ECDSA P-384, ML-DSA-44/65/87, LMS) | OpenSSL, liboqs | Host CPU |

**What this evaluation does not cover.** No FPGA or other hardware prototype was built. The
Caliptra subsystem is not instantiated in an FPGA, the reset-gating and boot-storage mediation of
the FPGA are not exercised, no physical or fault attacks are performed, and no field deployment or
user study was carried out. Timings from emulators (E2-E4) describe the emulated setup only and are
not hardware boot or attestation latencies. E5 numbers are host-CPU software timings, not Caliptra
hardware timings.

## Results (from `data/processed/`)

All 92 selected Caliptra ROM tests passed (E1); every negative scenario in E2-E4 was rejected or
detected in every trial and every approved configuration was accepted in every trial. See
`data/processed/SUMMARY.md` for the full tables, including two notable observations:

* **E2 `anchor_removed`** - when the public key is absent from U-Boot's control device tree, an
  unsigned image boots. Verification is only as strong as the protection of the trust anchor,
  which is the role the architecture assigns to the authenticated FPGA configuration.
* **E4 `untrusted_root`** - the DMTF sample requester detects a chain from an unknown root
  (`LIBSPDM_STATUS_VERIF_NO_AUTHORITY`) but, under its sample policy, continues. The fleet
  appraisal policy must treat this status as a failure.

## Hardware prototype (Raspberry Pi 4)

`hardware/raspberry-pi/` contains a complete plan and scripts to repeat E2-E5 on real hardware:
a Raspberry Pi 4 with a discrete TPM 2.0, U-Boot verified boot on the SD-card boot path, a
relay-switched power supply for cold-boot and power-loss trials, and SPDM and remote appraisal
over the network. See `hardware/raspberry-pi/README.md` for the hardware list, wiring, setup
and run steps.

## Repository layout

```
setup/install_tools.sh   installs all tools without root (Ubuntu 22.04); setup/env.sh puts them on PATH
experiments/e1..e5/      one directory per experiment; each run.sh documents its scenarios
run_all.sh               rebuilds and reruns everything, then regenerates data/processed
analysis/summarize.py    raw logs -> tables (standard library only)
data/raw/                CSV results, UART/requester/responder logs, SPDM packet captures, benchmark outputs
data/processed/          tables used in the paper
paper/                   pointer to the preprint
hardware/raspberry-pi/   Raspberry Pi 4 + TPM prototype: plan, Pi scripts, Pico firmware, host test driver
```

## Reproducing the results

The reported data were produced on Ubuntu 22.04 (x86_64). Any recent Ubuntu or Debian should work.
Root access is **not** required. About 8 GB of free disk space and network access to GitHub,
the Ubuntu archive and `static.rust-lang.org` are needed.

### Step 1 - get the repository

```bash
git clone https://github.com/nsinghksw/HROT_SecureBoot_Caliptra.git
cd HROT_SecureBoot_Caliptra
```

### Step 2 - install the tools

Without root (installs into `$HOME/hrot-tools`, about 5 minutes):

```bash
setup/install_tools.sh
source setup/env.sh            # run this in every new shell
```

With root, the same tools can come from the system package manager instead:

```bash
sudo apt-get install qemu-system-arm qemu-utils swtpm swtpm-tools tpm2-tools u-boot-tools \
  device-tree-compiler gcc-aarch64-linux-gnu cmake ninja-build flex bison m4 autoconf help2man \
  libssl-dev bc cpio cryptsetup-bin python3-pyelftools git curl
curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain 1.96
rustup target add --toolchain 1.96 riscv32imc-unknown-none-elf
```

Check the installation:

```bash
qemu-system-aarch64 --version; swtpm --version; tpm2_quote --version; cmake --version; rustc +1.96 --version
```

### Step 3 - run everything

```bash
./run_all.sh                   # build trees go to $HROT_WORK (default $HOME/hrot-work)
```

`run_all.sh` builds each project at the pinned commit, runs E1 to E5, and regenerates
`data/processed/`. On a 4-core laptop the whole run takes about 45 minutes, most of it E1.

To start from empty results, move `data/raw` aside first; every script skips trials that are
already recorded in its CSV, so an interrupted run can simply be restarted.

### Step 4 - run or rerun a single experiment

Set a work directory once: `W=$HOME/hrot-work; RAW=$PWD/data/raw`

| Exp. | Build | Run | Output |
|------|-------|-----|--------|
| E1 Caliptra ROM | `experiments/e1_caliptra_rom/build.sh $W/caliptra-sw` (about 10 min the first time; re-run until it prints `built`) | `experiments/e1_caliptra_rom/run.sh $W/caliptra-sw $RAW/e1_caliptra_rom_results.csv 1000000` (about 25 min, 92 tests) | `e1_caliptra_rom_results.csv`, `e1_logs/` |
| E2 Boot chain | `experiments/e2_host_boot_chain/run.sh $W/e2 $RAW build` (about 1 min) | `experiments/e2_host_boot_chain/run.sh $W/e2 $RAW run 20 1000000` (about 2 min, 180 boots) | `e2_boot_results.csv`, `e2_logs/` |
| E3 TPM appraisal | - | `E3_WORK=$W/e3 experiments/e3_tpm_attestation/run.sh $RAW 30 1000000` (about 1 min, 180 trials) | `e3_tpm_results.csv` |
| E4 SPDM | `experiments/e4_spdm/run.sh $W/spdm-emu $RAW build` (about 1 min) | `E4_WORK=$W/e4 experiments/e4_spdm/run.sh $W/spdm-emu $RAW run 30 1000000` (about 2 min, 120 trials) | `e4_spdm_results.csv`, `e4_logs/` |
| E5 Verify cost | `experiments/e5_pqc_benchmarks/run.sh $W/e5 $RAW/e5 build` | `experiments/e5_pqc_benchmarks/run.sh $W/e5 $RAW/e5 bench 3` (run 3 times, about 1 min each) | `e5/` |

Then regenerate the tables:

```bash
python3 analysis/summarize.py
cat data/processed/SUMMARY.md
```

### What you should see

* E1: 92 rows, all `pass`.
* E2: `good` and `anchor_removed` boot (`payload_reached`); `tampered`, `wrong_key`, `unsigned`
  and `legacy_uimage` are rejected; `verity_good` is accepted and the other two verity cases are rejected.
* E3: `good` accepted; `tampered` and `reordered` rejected by the reference comparison; `replay`,
  `swapped` and `forged_pcrs` rejected by quote validation.
* E4: `good` succeeds; `wrong_key` gives `auth_failed`; `untrusted_root` gives `no_authority`;
  `tampered_chain` gives `responder_refused_chain`.
* E5: timings depend on the CPU; compare the relative order of the algorithms, not absolute values.

Each experiment checks itself: if an approved configuration is not accepted, the script stops with
`harness error` instead of recording results. That points to a setup problem, not to a result.

### Troubleshooting

* **E1 fails to build firmware with `can't find crate for core` or `incompatible version of rustc`** -
  make sure `RUSTUP_TOOLCHAIN=1.96` is set (the scripts set it) and the RISC-V target is installed
  for 1.96. Some dependencies pin other toolchains; the variable overrides them.
* **E2 stops with `prep failed`** - QEMU could not find its firmware files; `source setup/env.sh`
  sets `QEMU_DATA_DIR`. Delete `$W/e2/prep.done` and run again.
* **E3 reports `tpm:warn ... DA lockout`** - delete `$W/e3` and run again; the script provisions a
  fresh software TPM and shuts it down cleanly after every trial.
* **E4 port already in use** - another `spdm_responder_emu` is still running; stop it and run again.
* **E4 packet captures** are stored base64-encoded (`*.pcap.b64`); restore one with
  `base64 -d data/raw/e4_logs/good.pcap.b64 > good.pcap` and open it in Wireshark.

## Environment used for the reported data

* Laptop with a 12th Gen Intel Core i7-1250U; experiments ran in an Ubuntu 22.04.5 Linux VM
  (4 vCPU, 4 GB RAM)
* Rust 1.96.1; caliptra-sw `916e8528f13512f8194c2b4c8348da0038d49b9e`
* U-Boot v2026.10; QEMU 6.2.0; veritysetup 2.4.3
* swtpm 0.6.3; tpm2-tools 5.2
* spdm-emu `48266225586e97242dda952056e7cd3a65242eb4`, libspdm `2a44d71c982ac08a50ab682290c9c88ca2a52230`,
  mbedtls `82e69999f91126589a28b70dd75b69fbcabe2711`
* liboqs `f555bd2b075660cd4699fcadce738ad4d543bb7d`; OpenSSL 3.0.2

## Third-party software

The scripts download third-party projects at pinned commits; none is redistributed here. Each
remains under its own license (caliptra-sw: Apache-2.0; U-Boot: GPL-2.0; liboqs: MIT;
spdm-emu/libspdm: BSD-3-Clause; Mbed TLS: Apache-2.0).

## License

MIT - see `LICENSE`.
