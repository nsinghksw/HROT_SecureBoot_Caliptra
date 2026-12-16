#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
#
# Remote appraisal of the Pi's hardware TPM by a verifier on the host (Linux or WSL2 Ubuntu;
# needs tpm2-tools, openssl, python3, ssh/scp with key login to the Pi).
#
# At boot, hrot-agent extends PCR 23 with the digests of u-boot.bin, good.itb, test.itb,
# config.txt and /opt/robot/model.bin, in that order. The verifier computes the reference
# PCR 23 value from its own copies of the approved files, sends a fresh nonce, and checks
# the quote signature against the enrolled attestation key, the nonce, and the PCR digest.
#
# Scenarios (each trial reboots the Pi first, so PCRs start from reset):
#   good           approved files                                        -> accept
#   tampered_model one byte of /opt/robot/model.bin changed              -> reject (reference)
#   replay         an earlier valid quote is returned                    -> reject (nonce)
#   forged_pcrs    tampered boot, PCR values of an approved boot attached -> reject (quote check)
#   swapped        quote from a different TPM (host software TPM)         -> reject (signature)
#
# Usage: run_attestation_trials.sh <pi ssh target> <out dir> [trials]
set -u
PI=${1:?pi ssh target, e.g. pi@hrot-pi.local}; OUT=${2:?out dir}; N=${3:-20}
mkdir -p "$OUT"; CSV=$OUT/pi_attestation_results.csv; W=$OUT/attest_work; mkdir -p "$W"
[ -s "$CSV" ] || echo "scenario,trial,expected,verdict,reason,quote_ms,appraise_ms,utc_time" > "$CSV"
S="ssh -o BatchMode=yes $PI"
ms() { date +%s%3N; }
reboot_pi() { $S 'sudo systemctl reboot' >/dev/null 2>&1; sleep 20
  for i in $(seq 60); do $S 'systemctl is-active hrot-agent' 2>/dev/null | grep -q active && return 0; sleep 3; done
  echo "Pi did not come back" >&2; exit 2; }

# --- one-time enrolment: AK on the Pi's TPM, approved file copies
if [ ! -f "$W/ak.pub.pem" ]; then
  $S 'export TPM2TOOLS_TCTI=device:/dev/tpmrm0; cd /tmp &&
      sudo -E tpm2_evictcontrol -C o -c 0x81010002 >/dev/null 2>&1;
      sudo -E tpm2_createek -c ek.ctx -G ecc -u ek.pub >/dev/null &&
      sudo -E tpm2_createak -C ek.ctx -c ak.ctx -G ecc -g sha256 -s ecdsa -u ak.pub -f pem -n ak.name >/dev/null &&
      sudo -E tpm2_flushcontext -t >/dev/null; sudo -E tpm2_evictcontrol -C o -c ak.ctx 0x81010002 >/dev/null && sudo cat ak.pub' > "$W/ak.pub.pem"
  for f in /boot/firmware/u-boot.bin /boot/firmware/good.itb /boot/firmware/test.itb /boot/firmware/config.txt /opt/robot/model.bin; do
    $S "sudo cat $f" > "$W/approved_$(basename "$f")"; done
fi
REFDIGEST=$(python3 - "$W" <<'PY'
import hashlib, sys, os
w = sys.argv[1]; pcr = bytes(32)
for n in ["u-boot.bin", "good.itb", "test.itb", "config.txt", "model.bin"]:
    pcr = hashlib.sha256(pcr + hashlib.sha256(open(os.path.join(w, "approved_" + n), "rb").read()).digest()).digest()
print(hashlib.sha256(pcr).hexdigest())   # quote pcrDigest over the single selected PCR 23
PY
)

quote_pi() { # $1 nonce -> q.msg q.sig q.pcrs in $W
  $S "export TPM2TOOLS_TCTI=device:/dev/tpmrm0; cd /tmp && sudo -E tpm2_quote -c 0x81010002 -l sha256:23 -q $1 -m q.msg -s q.sig -o q.pcrs -g sha256 >/dev/null && sudo tar cf - q.msg q.sig q.pcrs" | tar xf - -C "$W"; }
appraise() { # -> verdict,reason
  if ! tpm2_checkquote -u "$W/ak.pub.pem" -m "$W/q.msg" -s "$W/q.sig" -f "$W/q.pcrs" -g sha256 -q "$1" >/dev/null 2>&1; then
    echo "reject,quote_signature_or_nonce_invalid"; return; fi
  local got; got=$(tpm2_print -t TPMS_ATTEST "$W/q.msg" | sed -n 's/.*pcrDigest: //p')
  [ "$got" = "$REFDIGEST" ] && echo "accept,matches_reference" || echo "reject,pcr_mismatch_vs_reference"; }

for t in $(seq 1 "$N"); do for s in good tampered_model replay forged_pcrs swapped; do
  grep -q "^$s,$t," "$CSV" && continue
  case $s in replay|forged_pcrs) [ -f "$W/old.nonce" ] || continue;; esac
  exp=reject; [ $s = good ] && exp=accept
  if [ $s = tampered_model ] || [ $s = forged_pcrs ]; then
    $S "sudo python3 -c \"p='/opt/robot/model.bin';d=bytearray(open(p,'rb').read());d[4096]^=1;open(p,'wb').write(d)\""
  fi
  [ $s != swapped ] && reboot_pi
  nonce=$(openssl rand -hex 20); q0=$(ms)
  if [ $s = swapped ]; then   # a different device: software TPM on the host with its own AK
    command -v swtpm >/dev/null || { echo "swtpm not installed on host; skipping swapped"; continue; }
    mkdir -p "$W/other"; swtpm socket --tpmstate dir="$W/other" --tpm2 --server type=tcp,port=2421 --ctrl type=tcp,port=2422 --flags not-need-init,startup-clear >/dev/null 2>&1 &
    sp=$!; sleep 1; export TPM2TOOLS_TCTI=swtpm:port=2421
    tpm2_createek -c "$W/oek.ctx" -G ecc >/dev/null && tpm2_createak -C "$W/oek.ctx" -c "$W/oak.ctx" -G ecc -g sha256 -s ecdsa >/dev/null
    tpm2_quote -c "$W/oak.ctx" -l sha256:23 -q "$nonce" -m "$W/q.msg" -s "$W/q.sig" -o "$W/q.pcrs" -g sha256 >/dev/null
    tpm2_shutdown -c >/dev/null 2>&1; kill $sp; wait $sp 2>/dev/null; unset TPM2TOOLS_TCTI
  else
    quote_pi "$nonce"
  fi
  q1=$(ms)
  [ $s = replay ] && { cp "$W/old.msg" "$W/q.msg"; cp "$W/old.sig" "$W/q.sig"; cp "$W/old.pcrs" "$W/q.pcrs"; }
  [ $s = forged_pcrs ] && cp "$W/old.pcrs" "$W/q.pcrs"
  a0=$(ms); v=$(appraise "$nonce"); a1=$(ms)
  if [ $s = good ] && [ "${v%%,*}" != accept ]; then echo "harness error: approved boot rejected ($v)" >&2; exit 3; fi
  [ $s = good ] && [ ! -f "$W/old.nonce" ] && { cp "$W/q.msg" "$W/old.msg"; cp "$W/q.sig" "$W/old.sig"; cp "$W/q.pcrs" "$W/old.pcrs"; echo "$nonce" > "$W/old.nonce"; }
  if [ $s = tampered_model ] || [ $s = forged_pcrs ]; then $S "sudo cp /var/lib/hrot/model.approved /opt/robot/model.bin"; fi
  echo "$s,$t,$exp,$v,$((q1-q0)),$((a1-a0)),$(date -u +%FT%TZ)" | tee -a "$CSV"
done; done
