# Raspberry Pi 4 hardware prototype - test plan

This kit repeats the emulated experiments (E2-E5) on real hardware: a Raspberry Pi 4 as the
robot host, a discrete TPM 2.0 as the hardware root of trust for measurement and attestation,
U-Boot verified boot on the real SD-card boot path, a real power switch for cold boots and
power-loss tests, and the real network for SPDM and remote appraisal. Caliptra itself is
still exercised by E1 on its emulator; on the Pi the TPM stands in for its evidence role.

> Status: the scripts are written against the documented Raspberry Pi, U-Boot and TPM
> interfaces. The image-build script and the signed images were dry-run with a cross
> compiler (all signature checks behave as intended), but nothing here has run on a Pi yet.
> Expect to adjust details such as pin numbers or COM ports on the first run.

## 1. Hardware

| Item | Qty | Notes |
|------|-----|-------|
| Raspberry Pi 4 Model B (4 GB or 8 GB) | 1 (2 recommended) | Pi 4, not Pi 5: U-Boot support for the Pi 5 is still incomplete. A second Pi is a spare and can serve as the "other device". |
| Official Raspberry Pi USB-C power supply (5.1 V, 3 A) | 1 | |
| microSD card, 32 GB, A1/A2 class | 2 | One working card, one spare image. |
| TPM 2.0 add-on for the Pi with an Infineon SLB 9670/9672 (e.g. Infineon OPTIGA TPM SLB 9672 RPi evaluation board, LetsTrust TPM) | 1 | SPI; enabled with `dtoverlay=tpm-slb9670`. |
| USB-to-TTL serial adapter, 3.3 V logic (FTDI FT232RL or CP2102) | 1 | Serial console for U-Boot and kernel logs. |
| Raspberry Pi Pico (or Pico W) | 1 | Drives the power relay from the host over USB. |
| 1-channel relay module rated at least 5 V / 3 A DC on the contacts (opto-isolated), or a logic-level MOSFET switch module | 1 | Switches only the Pi's 5 V line. |
| USB-C power pass-through breakout (male-female) | 1 | Gives access to VBUS so the relay can switch it. |
| Female-female jumper wires; 40-pin GPIO stacking header or ribbon breakout | 1 set | Needed if the TPM board covers the UART pins. |
| Ethernet cable (or the same Wi-Fi network as the host) | 1 | |
| Host computer: your Windows laptop with Python 3 and WSL2 (Ubuntu) | 1 | Python runs the power/serial trials; WSL2 runs the attestation and SPDM verifier. |
| Optional: inline USB-C power meter | 1 | Board power with and without verification. |
| Optional: small Pi-compatible rover/robot chassis kit and a power bank | 1 | For the field run on a moving platform. |

Check current prices and availability with your usual supplier; any of the listed TPM boards works
as long as it uses an SLB 9670/9672 on SPI.

## 2. Wiring

```
USB-C PSU --> [USB-C breakout: VBUS through relay COM/NO, GND straight] --> Pi 4 USB-C power
Pico GP15 --> relay IN        Pico VBUS (5 V) --> relay VCC        Pico GND --> relay GND
Pico USB  --> host USB (COMx)
USB-UART GND --> Pi pin 6 (GND)
USB-UART RX  --> Pi pin 8  (GPIO14, TXD)
USB-UART TX  --> Pi pin 10 (GPIO15, RXD)        (do NOT connect the adapter's VCC)
USB-UART USB --> host USB (COMy)
TPM board    --> Pi GPIO header (SPI0), per the board's documentation
```

Only the 5 V DC line is switched; never switch mains with this setup. If your relay module
switches on a LOW input, set `RELAY_ACTIVE_HIGH = False` in `pico/main.py`.

## 3. One-time setup

**P0 - SD card.** With Raspberry Pi Imager write *Raspberry Pi OS Lite (64-bit)*. In the Imager
settings set hostname `hrot-pi`, user `pi`, enable SSH with *public-key authentication* (paste the
host's `~/.ssh/id_ed25519.pub`; create it with `ssh-keygen -t ed25519` if needed), and configure
the network. Boot the Pi, then from the host: `ssh pi@hrot-pi.local` and `sudo -n true` (the
Imager user normally has password-less sudo; the scripts need it).

**P1 - Pi base setup** (on the Pi):
```bash
git clone https://github.com/nsinghksw/HROT_SecureBoot_Caliptra.git
cd HROT_SecureBoot_Caliptra
sudo hardware/raspberry-pi/pi/01_setup_pi.sh
sudo reboot
# after reboot:
ls /dev/tpmrm0 && TPM2TOOLS_TCTI=device:/dev/tpmrm0 tpm2_getrandom 8 --hex
```

**P2 - U-Boot, keys and test images** (on the Pi, about 15-25 minutes):
```bash
cd HROT_SecureBoot_Caliptra
sudo hardware/raspberry-pi/pi/02_build_boot_images.sh
sudo reboot
```
Watch the serial console (PuTTY on COMy, 115200 8N1): the U-Boot banner, `Verifying Hash
Integrity ... sha256,rsa2048:dev+ OK`, the kernel log, then
`HROT_READY image=test tpm=yes measured=5 verity=ok ...`.
If anything goes wrong, put the SD card in the laptop and copy `config.txt.hrot-orig`
(or `config.txt.hrot-direct`) over `config.txt` on the boot partition to boot the normal kernel again.

**P3 - Pico.** Install MicroPython on the Pico (hold BOOTSEL, plug in, copy the UF2 from
micropython.org), then copy `pico/main.py` to it with Thonny. Test from Thonny's shell:
type `PING` and expect `PONG`.

**P4 - Host tools.**
* Windows: install Python 3, then `pip install pyserial`. Find the COM ports of the Pico and the
  USB-UART adapter in Device Manager.
* WSL2 Ubuntu: `sudo apt install tpm2-tools swtpm swtpm-tools openssl python3 cmake ninja-build git build-essential`,
  copy the same ssh key into WSL (`~/.ssh`), and clone this repository there too.
* Check everything: `python hardware/raspberry-pi/host/hrot_host.py check --serial COMy --power pico:COMx --pi pi@hrot-pi.local`

## 4. Running the experiments

All results go to `results-pi/` (CSV per experiment plus a serial log per boot). Every script is
resumable and stops with `harness error` if an approved configuration is rejected.

| Step | What | Command (from the repository root) | Approx. time |
|------|------|------------------------------------|--------------|
| H1 | Verified boot on hardware: baseline (direct kernel), good, tampered, wrong key, unsigned, legacy, anchor removed - 20 cold boots each | Windows: `python hardware\raspberry-pi\host\hrot_host.py boot --serial COMy --power pico:COMx --trials 20` | 2-3 h |
| H2 | Power loss during an update, in-place vs atomic write - 30 each | `python hardware\raspberry-pi\host\hrot_host.py powerloss --serial COMy --power pico:COMx --trials 30` | 1-1.5 h |
| H3 | Remote appraisal with the hardware TPM: good, tampered model file, replay, forged PCRs, other device - 20 each | WSL: `hardware/raspberry-pi/host/run_attestation_trials.sh pi@hrot-pi.local results-pi 20` | 1.5-2 h |
| H4 | SPDM over the network (responder on the Pi, verifier on the host) - 30 each | Pi: `experiments/e4_spdm/run.sh ~/spdm-emu ~/tmp build`; WSL: the same build, then `hardware/raspberry-pi/host/run_spdm_trials.sh pi@hrot-pi.local <pi-ip> ~/spdm-emu /home/pi/spdm-emu results-pi 30` | 30 min + builds |
| H5 | Signature-verification cost on the Pi's Cortex-A72 | Pi: `experiments/e5_pqc_benchmarks/run.sh ~/e5 ~/results-pi/e5 build` then `... bench 3` three times | 15 min |
| H6 | Field run: the Pi on the rover (or on the desk) booting every 30 minutes for 4 days, plus one H3 round per day | `python hardware\raspberry-pi\host\hrot_host.py field --serial COMy --power pico:COMx --trials 200 --interval-min 30` | 4 days |
| H7 | Tables | `python hardware/raspberry-pi/host/summarize_pi.py results-pi` | - |

Expected outcomes:
* **H1** `good` boots the test image; `tampered`, `wrong_key`, `unsigned` and `legacy_uimage` are
  rejected by U-Boot and the Pi comes up from the recovery image (`rejected_then_recovery`);
  `anchor_removed` boots the unsigned image, because the key lives in an unprotected file on the SD
  card (see H8). Boot time `good` vs `baseline` is the measured cost of verification.
* **H2** with the atomic method the Pi always boots either the old or the new signed image; with the
  in-place method some cuts leave a corrupt test image, which U-Boot rejects and the Pi falls back to
  recovery - it should never fail to boot.
* **H3/H4** as in E3/E4, now with a hardware TPM, a real network and the Pi's CPU.

## 5. Optional hardening steps

**H8 - Protect the anchor with Raspberry Pi signed boot.** The Pi 4 bootloader can verify a signed
`boot.img` (firmware, device tree with the U-Boot key, U-Boot) before running it. Follow Raspberry Pi's
`usbboot` *secure-boot-recovery* and *secure-boot-example* instructions, first with the reversible
EEPROM setting (`SIGNED_BOOT=1`, no OTP programming). Then rerun H1 with `--scenarios anchor_removed`:
the modified boot image should now be refused by the Pi's own bootloader. **Do not program the
customer key into OTP (`program_pubkey=1`) on a board you want to reuse: it is permanent.**

**H9 - Measured boot in U-Boot.** U-Boot can extend PCRs itself (`CONFIG_MEASURED_BOOT`) if it can
reach the SPI TPM. This needs the SPI and TPM nodes in U-Boot's device tree and may need extra driver
work on the Pi 4; until then the agent measures in early user space into PCR 23, which it resets at the
start of each boot. Record which of the two was used.

## 6. Collecting and publishing the results

```bash
python hardware/raspberry-pi/host/summarize_pi.py results-pi
mkdir -p data/raw/pi && cp -r results-pi/* data/raw/pi/
git add data/raw/pi && git commit -m "Add Raspberry Pi 4 prototype results" && git push
```
Keep every CSV row and every log, including failed trials and harness errors.

## 7. How the steps map to the evaluation plan in the paper

| Paper stage | Pi step |
|-------------|---------|
| 2 Enforcement (good / altered / wrong-signer images, reset gating) | H1, H8 |
| 3 Host chain (signed boot configuration, dm-verity, unsigned alternate boot) | H1 |
| 5 Evidence (stale, forged, relayed, substituted evidence) | H3, H4 |
| 6 Recovery (power loss at a persistent write) | H2 |
| 7 Limits (latency, power, cost against the native-boot baseline) | H1 timing, H5, power meter |
| Realistic operation | H6 |

The Pi with a discrete TPM implements the external-root-of-trust role with commodity parts; it is not
the FPGA-hosted Caliptra design, and results should be reported under that name.
