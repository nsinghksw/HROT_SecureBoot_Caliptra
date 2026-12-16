#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# E3: Measured boot and remote appraisal with a software TPM 2.0 (swtpm + tpm2-tools).
#
# A "device" TPM is provisioned once with a restricted attestation key (AK). For every
# trial the TPM is power-cycled (swtpm restarted), the boot components are measured
# into PCRs 0/4/8/9 (sha256), and a verifier issues a fresh nonce and appraises the
# quote against (a) the enrolled AK, (b) its nonce and (c) reference PCR values.
#
# Scenarios
#   good          approved components, fresh quote                        -> expect accept
#   tampered      one component modified (kernel)                         -> expect reject
#   replay        attacker returns an earlier valid quote (stale nonce)   -> expect reject
#   swapped       quote produced by a different TPM/AK                    -> expect reject
#   forged_pcrs   tampered boot; attacker sends approved PCR values with it -> expect reject
#   reordered     approved components measured in a different order       -> expect reject
#
# Usage: run.sh <out_dir> [trials per scenario] [time budget seconds]
# Results are appended to <out_dir>/e3_tpm_results.csv; finished trials are skipped.
set -u
OUT=${1:?out dir}; N=${2:-30}; BUDGET=${3:-150}
mkdir -p "$OUT"; CSV=$OUT/e3_tpm_results.csv
[ -s "$CSV" ] || echo "scenario,trial,expected,verdict,reason,quote_ms,appraise_ms,utc_time" > "$CSV"
W=${E3_WORK:-$HOME/e3work}; mkdir -p "$W"; cd "$W"
START=$(date +%s)
ms() { date +%s%3N; }

start_tpm() { # $1 state dir, $2 port
  swtpm socket --tpmstate dir="$1" --tpm2 --server type=tcp,port="$2" \
    --ctrl type=tcp,port=$(( $2 + 1 )) --flags not-need-init,startup-clear >/dev/null 2>&1 &
  echo $! > "$1.pid"; for i in $(seq 50); do tpm2_pcrread -T "swtpm:port=$2" sha256:0 >/dev/null 2>&1 && return 0; sleep 0.1; done; return 1; }
stop_tpm() { tpm2_shutdown -c >/dev/null 2>&1   # orderly power-down, as firmware would do
  kill "$(cat "$1.pid")" 2>/dev/null; wait "$(cat "$1.pid")" 2>/dev/null; }

provision() { # $1 name, $2 port
  local d=$W/$1; [ -f "$d.ak.pub" ] && return 0; mkdir -p "$d"
  start_tpm "$d" "$2" || { echo "swtpm failed" >&2; exit 2; }
  export TPM2TOOLS_TCTI="swtpm:port=$2"
  tpm2_createek -c "$d.ek.ctx" -G ecc -u "$d.ek.pub" >/dev/null
  tpm2_createak -C "$d.ek.ctx" -c "$d.ak.ctx" -G ecc -g sha256 -s ecdsa -u "$d.ak.pub" -f pem -n "$d.ak.name" >/dev/null
  tpm2_flushcontext -t >/dev/null; tpm2_flushcontext -s >/dev/null
  tpm2_dictionarylockout -s -n 10000 -t 1 -l 1 >/dev/null   # test rig: avoid DA lockout across many power cycles
  tpm2_evictcontrol -C o -c "$d.ak.ctx" 0x81010002 >/dev/null || { echo "AK persist failed" >&2; stop_tpm "$d"; rm -f "$d.ak.pub"; exit 2; }
  stop_tpm "$d"; }

# Boot components (stand-ins with fixed content) and their reference digests
mkdir -p comp; for c in bootloader fit_image kernel rootfs_root_hash policy; do
  [ -f comp/$c ] || head -c 65536 /dev/urandom > comp/$c; done
cp comp/kernel comp/kernel.tampered; printf '\x01' | dd of=comp/kernel.tampered bs=1 seek=4096 conv=notrunc 2>/dev/null

measure() { # $@ ordered list of "pcr:file"
  for e in "$@"; do tpm2_pcrextend "${e%%:*}:sha256=$(sha256sum "${e#*:}" | cut -d' ' -f1)" >/dev/null; done; }
GOOD=(0:comp/bootloader 4:comp/fit_image 8:comp/kernel 9:comp/rootfs_root_hash 9:comp/policy)

# Reference PCR values: computed by the verifier from the approved digests alone
ref_pcr() { python3 - "$@" <<'PY'
import hashlib,sys
p={k:bytes(32) for k in (0,4,8,9)}
for e in sys.argv[1:]:
    i,f=e.split(':',1); i=int(i)
    p[i]=hashlib.sha256(p[i]+hashlib.sha256(open(f,'rb').read()).digest()).digest()
print(' '.join(f"{k}:{p[k].hex()}" for k in sorted(p)))
PY
}
REF=$(ref_pcr "${GOOD[@]}")
REFDIGEST=$(python3 -c "import hashlib,sys;print(hashlib.sha256(b\"\".join(bytes.fromhex(x.split(\":\")[1]) for x in sys.argv[1].split())).hexdigest())" "$REF")

appraise() { # $1 ak.pub $2 msg $3 sig $4 pcrs $5 nonce -> prints verdict,reason
  if ! tpm2_checkquote -u "$1" -m "$2" -s "$3" -f "$4" -g sha256 -q "$5" >/dev/null 2>&1; then
    echo "reject,quote_signature_or_nonce_invalid"; return; fi
  # The signed quote carries pcrDigest = SHA-256 over the selected PCR values (0,4,8,9).
  # Compare it with the digest of the verifier's reference values.
  local got; got=$(tpm2_print -t TPMS_ATTEST "$2" | sed -n 's/.*pcrDigest: //p')
  [ "$got" = "$REFDIGEST" ] && echo "accept,matches_reference" || echo "reject,pcr_mismatch_vs_reference"; }

provision device 2321; provision other 2331
DEV=$W/device; OTH=$W/other

trial() { # $1 scenario $2 trial index
  local s=$1 t=$2 port=2321 dir=$DEV exp=reject
  [ "$s" = good ] && exp=accept
  [ "$s" = swapped ] && { port=2331; dir=$OTH; }
  start_tpm "$dir" "$port" || return 1
  export TPM2TOOLS_TCTI="swtpm:port=$port"
  case $s in
    tampered|forged_pcrs)  measure 0:comp/bootloader 4:comp/fit_image 8:comp/kernel.tampered 9:comp/rootfs_root_hash 9:comp/policy ;;
    reordered) measure 0:comp/bootloader 4:comp/fit_image 8:comp/kernel 9:comp/policy 9:comp/rootfs_root_hash ;;
    *)         measure "${GOOD[@]}" ;;
  esac
  local nonce; nonce=$(openssl rand -hex 20)
  local qn=$nonce; [ "$s" = replay ] && qn=$(cat "$W/old.nonce")
  local q0; q0=$(ms)
  rm -f q.msg q.sig q.pcrs
  tpm2_quote -c 0x81010002 -l sha256:0,4,8,9 -q "$qn" -m q.msg -s q.sig -o q.pcrs -g sha256 >/dev/null 2>&1
  local qrc=$?; local q1; q1=$(ms)
  if [ $qrc -ne 0 ] && [ "$s" != swapped ]; then echo "harness error: tpm2_quote failed in $s/$t" >&2; stop_tpm "$dir"; exit 3; fi
  stop_tpm "$dir"
  [ "$s" = replay ] && { cp "$W/old.msg" q.msg; cp "$W/old.sig" q.sig; cp "$W/old.pcrs" q.pcrs; }
  # forged_pcrs: quote over a tampered boot, but the PCR list sent with it is the one from an approved boot
  [ "$s" = forged_pcrs ] && cp "$W/old.pcrs" q.pcrs
  local a0 v a1; a0=$(ms); v=$(appraise "$DEV.ak.pub" q.msg q.sig q.pcrs "$nonce"); a1=$(ms)
  [ "$s" = good ] && [ "$t" = 1 ] && [ ! -f "$W/old.nonce" ] && { cp q.msg "$W/old.msg"; cp q.sig "$W/old.sig"; cp q.pcrs "$W/old.pcrs"; echo "$nonce" > "$W/old.nonce"; }
  # harness self-check: an approved boot must be accepted, otherwise the setup is broken
  if [ "$s" = good ] && [ "${v%%,*}" != accept ]; then echo "harness error: good trial rejected ($v)" >&2; exit 3; fi
  echo "$s,$t,$exp,$v,$((q1-q0)),$((a1-a0)),$(date -u +%FT%TZ)" >> "$CSV"; }

for t in $(seq 1 "$N"); do for s in good tampered replay swapped forged_pcrs reordered; do
  grep -q "^$s,$t," "$CSV" && continue
  case $s in replay|forged_pcrs) [ -f "$W/old.nonce" ] || continue;; esac
  [ $(( $(date +%s) - START )) -ge "$BUDGET" ] && { echo "budget reached"; exit 0; }
  trial "$s" "$t"
done; done
echo "rows: $(( $(wc -l < "$CSV") - 1 ))"
