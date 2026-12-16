#!/usr/bin/env bash
# SPDM 1.3 between a responder on the Pi and a requester (verifier) on the host, over the
# real network (DMTF spdm-emu, TCP transport). Same scenarios as experiment E4:
#   good, untrusted_root, tampered_chain, wrong_key
# Needs spdm-emu built on BOTH machines with experiments/e4_spdm/run.sh <dir> <out> build
# (on the Pi it builds natively), and key-based ssh to the Pi.
#
# Usage: run_spdm_trials.sh <pi ssh target> <pi IP address> <host spdm-emu dir> <pi spdm-emu dir> <out dir> [trials]
#
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
set -u
PI=${1:?}; PIIP=${2:?}; HSRC=${3:?}; PSRC=${4:?}; OUT=${5:?}; N=${6:-30}
mkdir -p "$OUT"; CSV=$OUT/pi_spdm_results.csv; W=$OUT/spdm_work; mkdir -p "$W"
[ -s "$CSV" ] || echo "scenario,trial,expected,observed,requester_rc,wall_ms,utc_time" > "$CSV"
S="ssh -o BatchMode=yes $PI"
ALG="--ver 1.3 --asym ECDSA_P384 --hash SHA_384 --meas_hash SHA_384 --dhe SECP_384_R1 --aead AES_256_GCM"
PORT=4194

# key directories: requester side on the host, responder side on the Pi
prep_host() { local d=$W/$1; [ -d "$d" ] && return; mkdir -p "$d"; cp -r "$HSRC/libspdm/unit_test/sample_key" "$d/req"
  [ "$1" = untrusted_root ] && openssl req -batch -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes \
     -keyout "$d/other.key" -subj "/CN=untrusted root" -days 3650 -outform DER -out "$d/req/ecp384/ca.cert.der" 2>/dev/null; }
prep_pi() { $S "set -e; d=\$HOME/hrot-spdm/$1; [ -d \$d ] && exit 0; mkdir -p \$d; cp -r $PSRC/libspdm/unit_test/sample_key \$d/rsp
  case $1 in
    tampered_chain) python3 -c \"p='\$d/rsp/ecp384/bundle_responder.certchain.der';b=bytearray(open(p,'rb').read());b[len(b)-40]^=1;open(p,'wb').write(b)\" ;;
    wrong_key) openssl ecparam -name secp384r1 -genkey -noout -out \$d/rsp/ecp384/end_responder.key
               openssl pkcs8 -topk8 -nocrypt -in \$d/rsp/ecp384/end_responder.key -outform DER -out \$d/rsp/ecp384/end_responder.key.der
               openssl pkcs8 -topk8 -nocrypt -in \$d/rsp/ecp384/end_responder.key -out \$d/rsp/ecp384/end_responder.key.p8 ;;
  esac"; }

for t in $(seq 1 "$N"); do for s in good untrusted_root tampered_chain wrong_key; do
  grep -q "^$s,$t," "$CSV" && continue
  case $s in good) exp=success;; untrusted_root) exp=no_authority;; tampered_chain) exp=responder_refused_chain;; wrong_key) exp=auth_failed;; esac
  prep_host $s; prep_pi $s; d=$W/$s
  $S "cd \$HOME/hrot-spdm/$s/rsp && timeout 60 $PSRC/build/bin/spdm_responder_emu --trans TCP $ALG --exe_mode SHUTDOWN > ../rsp.log 2>&1" &
  rp=$!; sleep 2
  t0=$(date +%s%3N)
  ( cd "$d/req" && timeout 60 "$HSRC/build/bin/spdm_requester_emu" --trans TCP --ip "$PIIP" --port $PORT $ALG \
      --exe_conn VCA,DIGEST,CERT,CHAL,MEAS --exe_session KEY_EX,MEAS > "$d/req.log" 2>&1 ); rc=$?
  t1=$(date +%s%3N)
  wait $rp 2>/dev/null; $S "cat \$HOME/hrot-spdm/$s/rsp.log" > "$d/rsp.log" 2>/dev/null
  obs=other_failure
  if grep -q "certificate chain not loaded" "$d/rsp.log"; then obs=responder_refused_chain
  elif grep -q "do_authentication_via_spdm" "$d/req.log"; then obs=auth_failed
  elif grep -q "VERIF_NO_AUTHORITY" "$d/req.log"; then obs=no_authority
  elif [ $rc -eq 0 ] && ! grep -q "ERROR" "$d/req.log"; then obs=success; fi
  if [ $s = good ] && [ $obs != success ]; then echo "harness error: genuine responder failed; see $d/req.log" >&2; exit 3; fi
  echo "$s,$t,$exp,$obs,$rc,$((t1-t0)),$(date -u +%FT%TZ)" | tee -a "$CSV"
done; done
