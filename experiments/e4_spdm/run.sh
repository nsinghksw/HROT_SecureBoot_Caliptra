#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
# E4: SPDM 1.3 device authentication and signed measurements between the DMTF reference
# requester and responder (spdm-emu / libspdm, mbedtls backend), run as two local processes.
# Algorithms: ECDSA P-384 + SHA-384 (the classical set used by Caliptra 2.x identities).
#
# Scenarios
#   good             genuine responder, trusted root                        -> expect success
#   untrusted_root   verifier provisioned with a different root CA          -> expect no_authority
#                    (the DMTF sample requester logs LIBSPDM_STATUS_VERIF_NO_AUTHORITY and, by its
#                     sample policy, continues; an appraisal policy must treat this as a failure)
#   tampered_chain   one byte of the responder's certificate chain changed   -> expect responder_refused_chain
#                    (the responder's own load-time check rejects the chain)
#   wrong_key        responder signs with a key that does not match its cert -> expect auth_failed
#
# Usage: run.sh <spdm-emu dir> <out dir> [build|run] [trials] [time budget s]
set -u
SRC=${1:?spdm-emu dir}; OUT=${2:?out}; STEP=${3:-run}; N=${4:-30}; BUDGET=${5:-150}
SPDM_EMU_COMMIT=48266225586e97242dda952056e7cd3a65242eb4
if [ "$STEP" = build ]; then
  set -e
  if [ ! -f "$SRC/CMakeLists.txt" ]; then
    git init -q "$SRC"; git -C "$SRC" fetch -q --depth 1 https://github.com/DMTF/spdm-emu "$SPDM_EMU_COMMIT"
    git -C "$SRC" checkout -q FETCH_HEAD
    git -C "$SRC" submodule update -q --init --depth 1 libspdm
    git -C "$SRC/libspdm" submodule update -q --init --depth 1 os_stub/mbedtlslib/mbedtls
  fi
  cmake -S "$SRC" -B "$SRC/build" -G Ninja -DARCH=x64 -DTOOLCHAIN=GCC -DTARGET=Release -DCRYPTO=mbedtls -DBUILD_VALIDATOR_SAMPLES=OFF >/dev/null
  ninja -C "$SRC/build" spdm_requester_emu spdm_responder_emu; exit 0
fi
BIN=$SRC/build/bin; KEYS=$SRC/libspdm/unit_test/sample_key
mkdir -p "$OUT"; CSV=$OUT/e4_spdm_results.csv
[ -s "$CSV" ] || echo "scenario,trial,expected,observed,requester_rc,wall_ms,utc_time" > "$CSV"
W=${E4_WORK:-$HOME/e4work}; mkdir -p "$W"; START=$(date +%s)
ALG="--ver 1.3 --asym ECDSA_P384 --hash SHA_384 --meas_hash SHA_384 --dhe SECP_384_R1 --aead AES_256_GCM"

mkkeys() { # $1 scenario -> key dirs for responder (rsp) and requester (req)
  local d=$W/$1; [ -d "$d" ] && return 0; mkdir -p "$d"; cp -r "$KEYS" "$d/rsp"; cp -r "$KEYS" "$d/req"
  case $1 in
    untrusted_root)
      openssl req -batch -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes -keyout "$d/other.key" \
        -subj "/CN=untrusted root" -days 3650 -outform DER -out "$d/req/ecp384/ca.cert.der" 2>/dev/null ;;
    tampered_chain)
      python3 - "$d/rsp/ecp384/bundle_responder.certchain.der" <<'PY'
import sys; p=sys.argv[1]; d=bytearray(open(p,'rb').read()); d[len(d)-40]^=0x01; open(p,'wb').write(d)
PY
      ;;
    wrong_key)
      openssl ecparam -name secp384r1 -genkey -noout -out "$d/rsp/ecp384/end_responder.key" 2>/dev/null
      openssl pkcs8 -topk8 -nocrypt -in "$d/rsp/ecp384/end_responder.key" -outform DER -out "$d/rsp/ecp384/end_responder.key.der" 2>/dev/null
      openssl pkcs8 -topk8 -nocrypt -in "$d/rsp/ecp384/end_responder.key" -out "$d/rsp/ecp384/end_responder.key.p8" 2>/dev/null ;;
  esac; }

trial() { # $1 scenario $2 trial
  local s=$1 t=$2 d=$W/$1
  local exp; case $s in good) exp=success;; untrusted_root) exp=no_authority;; tampered_chain) exp=responder_refused_chain;; wrong_key) exp=auth_failed;; esac
  mkkeys "$s"
  ( cd "$d/rsp" && exec "$BIN/spdm_responder_emu" $ALG --exe_mode SHUTDOWN > "$d/rsp.log" 2>&1 ) &
  local rp=$!; sleep 0.3
  local t0; t0=$(date +%s%3N)
  ( cd "$d/req" && timeout 30 "$BIN/spdm_requester_emu" $ALG --exe_conn VCA,DIGEST,CERT,CHAL,MEAS --exe_session KEY_EX,MEAS \
      --pcap "$d/trial.pcap" > "$d/req.log" 2>&1 ); local rc=$?
  local t1; t1=$(date +%s%3N)
  kill $rp 2>/dev/null; wait $rp 2>/dev/null
  local obs=other_failure
  if grep -q "certificate chain not loaded" "$d/rsp.log"; then obs=responder_refused_chain
  elif grep -q "do_authentication_via_spdm" "$d/req.log"; then obs=auth_failed
  elif grep -q "VERIF_NO_AUTHORITY" "$d/req.log"; then obs=no_authority
  elif [ $rc -eq 0 ] && ! grep -q "ERROR" "$d/req.log"; then obs=success; fi
  if [ "$s" = good ] && [ "$obs" != success ]; then echo "harness error: good trial failed; see $d/req.log" >&2; exit 3; fi
  [ "$t" = 1 ] && { mkdir -p "$OUT/e4_logs"; cp "$d/req.log" "$OUT/e4_logs/$s.requester.log"; cp "$d/rsp.log" "$OUT/e4_logs/$s.responder.log"; cp "$d/trial.pcap" "$OUT/e4_logs/$s.pcap" 2>/dev/null; }
  echo "$s,$t,$exp,$obs,$rc,$((t1-t0)),$(date -u +%FT%TZ)" >> "$CSV"; }

for t in $(seq 1 "$N"); do for s in good untrusted_root tampered_chain wrong_key; do
  grep -q "^$s,$t," "$CSV" && continue
  [ $(( $(date +%s) - START )) -ge "$BUDGET" ] && { echo "budget reached"; exit 0; }
  trial "$s" "$t"
done; done
echo "rows: $(( $(wc -l < "$CSV") - 1 ))"
