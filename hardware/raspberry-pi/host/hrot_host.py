#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
"""Host-side test driver for the Raspberry Pi 4 prototype (runs on Windows, macOS or Linux).

Needs: Python 3.9+, `pip install pyserial`, an OpenSSH client, key-based ssh to the Pi
(user with password-less sudo), the Pi's serial console on a USB-UART adapter, and a way to
switch the Pi's power (Pico + relay, a uhubctl-capable USB hub, or manual).

Sub-commands
  check      verify serial, power control and ssh
  boot       verified-boot trials: good, tampered, wrong_key, unsigned, legacy_uimage,
             anchor_removed, and baseline (direct kernel boot, no U-Boot) for timing
  powerloss  power cut at a random moment during an update (update_inplace, update_atomic)
  field      repeated normal boots over a long period (realistic-operation log)

Every trial appends one row to a CSV and keeps the full serial log of that boot.
"""
import argparse, csv, datetime, os, random, subprocess, sys, time

try:
    import serial  # pyserial
except ImportError:
    sys.exit("pip install pyserial")

MARKERS = {
    "uboot": "U-Boot ",
    "rejected": "HROT_TEST_REJECTED",
    "nobootable": "HROT_NO_BOOTABLE_IMAGE",
    "ready": "HROT_READY",
}
REASONS = ["Bad Data Hash", "Verification failed", "No 'signature'", "Wrong Image",
           "Bad FIT", "Unknown image format", "ERROR", "Failed"]


class Power:
    def __init__(self, spec):
        self.kind, _, self.arg = spec.partition(":")
        if self.kind == "pico":
            self.port = serial.Serial(self.arg, 115200, timeout=2)
            time.sleep(0.5); self.port.reset_input_buffer()

    def _pico(self, cmd):
        self.port.write((cmd + "\r\n").encode()); self.port.flush()
        deadline = time.time() + 10
        while time.time() < deadline:
            line = self.port.readline().decode(errors="replace").strip()
            if line.startswith(("OK", "PONG", "ERR")):
                return line
        raise RuntimeError("no answer from Pico for " + cmd)

    def on(self):
        if self.kind == "pico": self._pico("ON")
        elif self.kind == "uhubctl": subprocess.run(["uhubctl", *self.arg.split(), "-a", "on"], check=True, capture_output=True)
        else: input("Switch the Pi's power ON, then press Enter (timing starts now) ")

    def off(self):
        if self.kind == "pico": self._pico("OFF")
        elif self.kind == "uhubctl": subprocess.run(["uhubctl", *self.arg.split(), "-a", "off"], check=True, capture_output=True)
        else: input("Switch the Pi's power OFF, then press Enter ")

    def cut_after(self, ms):
        if self.kind == "pico": self._pico(f"CUT {ms}")
        else: time.sleep(ms / 1000); self.off()


def ssh(args, cmd, timeout=60):
    return subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", args.pi, cmd],
                          capture_output=True, text=True, timeout=timeout)


def wait_ssh(args, limit=180):
    t0 = time.time()
    while time.time() - t0 < limit:
        try:
            if ssh(args, "true", timeout=15).returncode == 0:
                return True
        except subprocess.TimeoutExpired:
            pass
        time.sleep(3)
    return False


def watch_boot(con, logf, limit):
    """Read the serial console until HROT_READY / no bootable image / timeout. Times in s from power-on."""
    t0 = time.monotonic(); seen = {}; reason = ""; ready = ""
    con.reset_input_buffer()
    while time.monotonic() - t0 < limit:
        raw = con.readline()
        if not raw:
            continue
        line = raw.decode(errors="replace").rstrip()
        t = time.monotonic() - t0
        logf.write(f"{t:9.3f} {line}\n")
        for k, m in MARKERS.items():
            if m in line and k not in seen:
                seen[k] = t
        if not reason and any(r in line for r in REASONS):
            reason = line.strip().replace(",", ";")[:120]
        if MARKERS["ready"] in line:
            ready = line[line.index(MARKERS["ready"]):].strip()
            break
        if MARKERS["nobootable"] in line:
            break
    return seen, reason, ready


def field(ready, key):
    for tok in ready.split():
        if tok.startswith(key + "="):
            return tok.split("=", 1)[1]
    return ""


def one_boot(args, power, con, scen, trial, outdir, select=True, cut_ms=None):
    if select:
        r = ssh(args, f"sudo hrot-select-scenario {scen} && sudo systemctl poweroff", timeout=90)
        time.sleep(args.shutdown_wait)
    power.off(); time.sleep(3)
    logp = os.path.join(outdir, "logs", f"{scen}_{trial:03d}.log")
    with open(logp, "w") as logf:
        power.on()
        seen, reason, ready = watch_boot(con, logf, args.boot_timeout)
    image = field(ready, "image")
    if ready and image == "test": observed = "booted_test_image"
    elif ready and image == "recovery": observed = "rejected_then_recovery"
    elif ready and image == "direct": observed = "booted_direct"
    else: observed = "no_boot"
    row = dict(scenario=scen, trial=trial, observed=observed, reason=reason,
               t_uboot_s=f"{seen.get('uboot', float('nan')):.3f}",
               t_rejected_s=f"{seen.get('rejected', float('nan')):.3f}",
               t_ready_s=f"{seen.get('ready', float('nan')):.3f}",
               verity=field(ready, "verity"), tpm=field(ready, "tpm"), test_itb=field(ready, "test_itb"),
               cut_ms="" if cut_ms is None else cut_ms,
               utc=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))
    return row


def append(csvp, row):
    new = not os.path.exists(csvp)
    with open(csvp, "a", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(row.keys()))
        if new: w.writeheader()
        w.writerow(row)


def done(csvp):
    if not os.path.exists(csvp): return set()
    with open(csvp, newline="") as f:
        return {(r["scenario"], int(r["trial"])) for r in csv.DictReader(f)}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["check", "boot", "powerloss", "field"])
    ap.add_argument("--serial", required=True, help="USB-UART port of the Pi console, e.g. COM4 or /dev/ttyUSB0")
    ap.add_argument("--power", default="manual", help="pico:COM5 | uhubctl:'-l 1-1 -p 2' | manual")
    ap.add_argument("--pi", default="pi@hrot-pi.local", help="ssh target of the Pi")
    ap.add_argument("--out", default="results-pi", help="output directory")
    ap.add_argument("--trials", type=int, default=20)
    ap.add_argument("--scenarios", default="baseline,good,tampered,wrong_key,unsigned,legacy_uimage,anchor_removed")
    ap.add_argument("--boot-timeout", type=float, default=150)
    ap.add_argument("--shutdown-wait", type=float, default=15)
    ap.add_argument("--max-cut-ms", type=int, default=3000, help="powerloss: latest cut after starting the update")
    ap.add_argument("--interval-min", type=float, default=60, help="field: minutes between boots")
    args = ap.parse_args()
    os.makedirs(os.path.join(args.out, "logs"), exist_ok=True)
    con = serial.Serial(args.serial, 115200, timeout=1)
    power = Power(args.power)

    if args.command == "check":
        print("ssh:", "ok" if wait_ssh(args, 20) else "FAILED")
        if power.kind == "pico": print("pico:", power._pico("PING"))
        print("serial port opened:", con.name); return

    if args.command == "boot":
        csvp = os.path.join(args.out, "pi_boot_results.csv"); have = done(csvp)
        scens = args.scenarios.split(",")
        for t in range(1, args.trials + 1):
            for s in scens:
                if (s, t) in have: continue
                if not wait_ssh(args): sys.exit("Pi not reachable over ssh; check it booted (recovery) and the network")
                row = one_boot(args, power, con, s, t, args.out)
                append(csvp, row); print(row["scenario"], row["trial"], row["observed"], row["t_ready_s"], row["reason"])
                if s == "good" and row["observed"] != "booted_test_image":
                    sys.exit("harness error: approved image did not boot - check the setup before continuing")
        wait_ssh(args); ssh(args, "sudo hrot-select-scenario reset")

    if args.command == "powerloss":
        csvp = os.path.join(args.out, "pi_powerloss_results.csv"); have = done(csvp)
        for t in range(1, args.trials + 1):
            for s in ("update_inplace", "update_atomic"):
                if (s, t) in have: continue
                if not wait_ssh(args): sys.exit("Pi not reachable over ssh")
                ssh(args, "sudo hrot-select-scenario reset")
                cut = random.randint(0, args.max_cut_ms)
                ssh(args, f"sudo hrot-select-scenario {s}")
                power.cut_after(cut); time.sleep(3)
                row = one_boot(args, power, con, s, t, args.out, select=False, cut_ms=cut)
                append(csvp, row); print(s, t, cut, row["observed"], row["test_itb"])
        wait_ssh(args); ssh(args, "sudo hrot-select-scenario reset")

    if args.command == "field":
        csvp = os.path.join(args.out, "pi_field_results.csv")
        t = len(done(csvp)) + 1
        while t <= args.trials:
            if not wait_ssh(args): print("ssh not reachable; power cycling anyway")
            row = one_boot(args, power, con, "good", t, args.out)
            row["scenario"] = "field"; append(csvp, row); print("field", t, row["observed"], row["t_ready_s"])
            t += 1; time.sleep(args.interval_min * 60)


if __name__ == "__main__":
    main()
