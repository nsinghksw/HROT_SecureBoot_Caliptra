#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
"""Tables from the Raspberry Pi results. Usage: python3 summarize_pi.py <results dir>"""
import csv, math, os, statistics, sys
from collections import Counter, defaultdict

D = sys.argv[1] if len(sys.argv) > 1 else "results-pi"
out = []

def rows(name):
    p = os.path.join(D, name)
    return list(csv.DictReader(open(p, newline=""))) if os.path.exists(p) else []

def num(v):
    try:
        x = float(v); return None if math.isnan(x) else x
    except (TypeError, ValueError):
        return None

def pct(v, q):
    v = sorted(v); return v[max(0, math.ceil(q * len(v)) - 1)] if v else None

def table(title, hdr, data):
    out.append(f"\n### {title}\n\n| " + " | ".join(hdr) + " |\n|" + "---|" * len(hdr))
    out.extend("| " + " | ".join("" if c is None else (f"{c:.2f}" if isinstance(c, float) else str(c)) for c in r) + " |" for r in data)

EXPECT = {"baseline": "booted_direct", "good": "booted_test_image", "tampered": "rejected_then_recovery",
          "wrong_key": "rejected_then_recovery", "unsigned": "rejected_then_recovery",
          "legacy_uimage": "rejected_then_recovery", "anchor_removed": "booted_test_image"}
r = rows("pi_boot_results.csv")
if r:
    by = defaultdict(list)
    for x in r: by[x["scenario"]].append(x)
    data = []
    for s, xs in by.items():
        ready = [v for v in (num(x["t_ready_s"]) for x in xs) if v is not None]
        data.append([s, len(xs), EXPECT.get(s, "?"), Counter(x["observed"] for x in xs).most_common(1)[0][0],
                     f"{sum(x['observed'] == EXPECT.get(s) for x in xs)}/{len(xs)}",
                     statistics.median(ready) if ready else None, pct(ready, 0.95)])
    table("Boot trials (time from power-on to HROT_READY, s)", ["scenario", "trials", "expected", "observed (mode)", "matched", "median", "p95"], data)

r = rows("pi_powerloss_results.csv")
if r:
    by = defaultdict(list)
    for x in r: by[x["scenario"]].append(x)
    table("Power loss during update", ["method", "trials", "booted new/old test image", "fell back to recovery", "no boot"],
          [[s, len(xs), sum(x["observed"] == "booted_test_image" for x in xs),
            sum(x["observed"] == "rejected_then_recovery" for x in xs), sum(x["observed"] == "no_boot" for x in xs)] for s, xs in by.items()])

r = rows("pi_field_results.csv")
if r:
    ready = [v for v in (num(x["t_ready_s"]) for x in r) if v is not None]
    table("Field run", ["boots", "booted verified image", "verity ok", "median ready s", "first", "last"],
          [[len(r), sum(x["observed"] == "booted_test_image" for x in r), sum(x["verity"] == "ok" for x in r),
            statistics.median(ready) if ready else None, r[0]["utc"], r[-1]["utc"]]])

for name, obs in (("pi_attestation_results.csv", "verdict"), ("pi_spdm_results.csv", "observed")):
    r = rows(name)
    if not r: continue
    by = defaultdict(list)
    for x in r: by[x["scenario"]].append(x)
    table(name, ["scenario", "trials", "expected", "observed (mode)", "matched"],
          [[s, len(xs), xs[0]["expected"], Counter(x[obs] for x in xs).most_common(1)[0][0],
            f"{sum(x['expected'] == x[obs] for x in xs)}/{len(xs)}"] for s, xs in by.items()])

open(os.path.join(D, "SUMMARY_PI.md"), "w").write("# Raspberry Pi results\n" + "\n".join(out) + "\n")
print("\n".join(out))
