# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
#
# MicroPython for a Raspberry Pi Pico that switches the Raspberry Pi 4's 5 V supply through a
# relay (or MOSFET) module. Copy to the Pico as main.py (e.g. with Thonny). The host talks to it
# over the Pico's USB serial port, one command per line:
#   PING        -> PONG
#   ON / OFF    -> switch the supply, reply "OK ON <ms>" / "OK OFF <ms>" (Pico ticks)
#   CUT <ms>    -> wait <ms> milliseconds, then switch off; reply "OK CUT <ms>"
import sys, utime, machine

RELAY_PIN = 15            # GP15 -> relay module IN
RELAY_ACTIVE_HIGH = True  # set False for relay modules that switch on a LOW input
relay = machine.Pin(RELAY_PIN, machine.Pin.OUT)
led = machine.Pin("LED", machine.Pin.OUT)

def power(on):
    relay.value(1 if on == RELAY_ACTIVE_HIGH else 0)
    led.value(1 if on else 0)

power(False)
while True:
    line = sys.stdin.readline().strip()
    if not line:
        continue
    cmd = line.split()
    if cmd[0] == "PING":
        print("PONG")
    elif cmd[0] == "ON":
        power(True); print("OK ON", utime.ticks_ms())
    elif cmd[0] == "OFF":
        power(False); print("OK OFF", utime.ticks_ms())
    elif cmd[0] == "CUT" and len(cmd) == 2:
        utime.sleep_ms(int(cmd[1])); power(False); print("OK CUT", cmd[1])
    else:
        print("ERR", line)
