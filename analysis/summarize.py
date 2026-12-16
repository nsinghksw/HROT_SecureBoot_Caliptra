#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
"""Turn the raw experiment logs in data/raw into the tables used in the paper.
Standard library only. Usage: python3 analysis/summarize.py [repo root]"""
import csv, glob, os, re, statistics, sys
from collections import Counter, defaultdict

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RAW, OUT = os.path.join(ROOT, 'data', 'raw'), os.path.join(ROOT, 'data', 'processed')
os.makedirs(OUT, exist_ok=True)
md = []

def rows(p):
    with open(p, newline='') as f: return list(csv.DictReader(f))

def write(name, header, data):
    with open(os.path.join(OUT, name), 'w', newline='') as f:
        w = csv.writer(f); w.writerow(header); w.writerows(data)
    md.append(f"\n### {name}\n\n| " + " | ".join(header) + " |\n|" + "---|" * len(header))
    md.extend("| " + " | ".join(str(x) for x in r) + " |" for r in data)

# ---------- E1: Caliptra ROM image validation (official caliptra-sw tests, sw-emulator)
E1_CLASSES = [
    ('Firmware SVN / anti-rollback',            r'svn'),
    ('Signature and PQC key-type checks',        r'header_verify|mldsa_verification|pqc_key_type'),
    ('Vendor/owner key identity and revocation', r'preamble_'),
    ('Image and manifest integrity (digests)',   r'digest_mismatch|toc_invalid_toc_digest|manifest_snapshot'),
    ('Image layout, load and entry bounds',      r'toc_|fmc_|runtime_|fw_padded|max_fw_image'),
    ('Debug-image / lifecycle policy',           r'debug_image|normal_image'),
    ('DICE certificate generation',              r'cert_test'),
    ('ROM ECDSA / ML-DSA verify commands',       r'verify_cmd'),
]
p = os.path.join(RAW, 'e1_caliptra_rom_results.csv')
if os.path.exists(p):
    r = rows(p); agg = defaultdict(Counter)
    for x in r:
        name = x['test'].split('::')[-1]
        cls = next((c for c, rx in E1_CLASSES if re.search(rx, name)), 'Other')
        agg[cls][x['result']] += 1
    data = [[c, sum(agg[c].values()), agg[c]['pass'], agg[c]['fail']] for c, _ in E1_CLASSES + [('Other', '')] if agg[c]]
    data.append(['Total', len(r), sum(a['pass'] for a in agg.values()), sum(a['fail'] for a in agg.values())])
    write('e1_caliptra_rom_summary.csv', ['test class', 'tests', 'passed', 'failed'], data)

# ---------- E2 / E3 / E4: scenario outcome tables
def outcome_table(fname, out, scen_key='scenario', exp_key='expected', obs_key='observed', extra=None):
    p = os.path.join(RAW, fname)
    if not os.path.exists(p): return
    r = rows(p); by = defaultdict(list)
    for x in r: by[x[scen_key]].append(x)
    data = []
    for s, xs in by.items():
        ok = sum(x[exp_key] == x[obs_key] for x in xs)
        line = [s, len(xs), xs[0][exp_key], Counter(x[obs_key] for x in xs).most_common(1)[0][0], f"{ok}/{len(xs)}"]
        if extra: line += extra(xs)
        data.append(line)
    hdr = ['scenario', 'trials', 'expected', 'observed (mode)', 'matched']
    if extra: hdr += extra(None)
    write(out, hdr, data)

outcome_table('e2_boot_results.csv', 'e2_boot_chain_summary.csv')
def e3extra(xs):
    if xs is None: return ['quote ms median', 'appraise ms median', 'reason']
    return [statistics.median(int(x['quote_ms']) for x in xs), statistics.median(int(x['appraise_ms']) for x in xs),
            Counter(x['reason'] for x in xs).most_common(1)[0][0]]
outcome_table('e3_tpm_results.csv', 'e3_tpm_attestation_summary.csv', obs_key='verdict', extra=e3extra)
def e4extra(xs):
    if xs is None: return ['wall ms median', 'wall ms p95']
    v = sorted(int(x['wall_ms']) for x in xs)
    return [statistics.median(v), v[max(0, int(round(0.95 * len(v))) - 1)]]
outcome_table('e4_spdm_results.csv', 'e4_spdm_summary.csv', extra=e4extra)

# ---------- E5: verification cost on the host CPU
res = defaultdict(list)
for f in glob.glob(os.path.join(RAW, 'e5', 'e5_liboqs_*.txt')):
    t = open(f).read(); alg = re.search(r'^(ML-DSA-\d+|LMS_\S+)\s', t, re.M)
    m = re.search(r'^verify\s*\|\s*(\d+)\s*\|\s*([\d.]+)\s*\|\s*([\d.]+)', t, re.M)
    if alg and m: res[alg.group(1)].append(float(m.group(3)))
for f in glob.glob(os.path.join(RAW, 'e5', 'e5_openssl_ecdsap384_*.txt')):
    m = re.search(r'384 bits ecdsa \(nistp384\)\s+\S+s\s+\S+s\s+[\d.]+\s+([\d.]+)', open(f).read())
    if m: res['ECDSA-P384 (OpenSSL)'].append(1e6 / float(m.group(1)))
cpu = ''
envs = sorted(glob.glob(os.path.join(RAW, 'e5', 'e5_environment_*.txt')))
if envs:
    lines = open(envs[-1]).read().splitlines()
    cpu = next((l.split(':', 1)[1].strip() for l in lines if l.startswith('model name')), '')
    osn = next((l.split('=', 1)[1] for l in lines if l.startswith('os=')), '')
    virt = next((l.split('=', 1)[1] for l in lines if l.startswith('virt=')), '')
    cpu += f"; OS: {osn}" if osn else ''
    cpu += f"; virtualization: {virt}" if virt else ''

order = ['ECDSA-P384 (OpenSSL)', 'ML-DSA-44', 'ML-DSA-65', 'ML-DSA-87', 'LMS_SHA256_H10_W4', 'LMS_SHA256_H10_W8']
data = [[a, len(res[a]), f"{statistics.mean(res[a]):.1f}", f"{min(res[a]):.1f}", f"{max(res[a]):.1f}"] for a in order if res[a]]
write('e5_verify_cost_host_cpu.csv', ['algorithm', 'runs', 'verify us (mean of runs)', 'min run', 'max run'], data)
md.append(f"\nE5 CPU: {cpu}")

with open(os.path.join(OUT, 'SUMMARY.md'), 'w') as f:
    f.write("# Processed results (generated by analysis/summarize.py)\n" + "\n".join(md) + "\n")
print("\n".join(md))
