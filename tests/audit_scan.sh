#!/usr/bin/env bash
# tests/audit_scan.sh — Black-box audit tim penguji: Nmap full-port + ApacheBench.
# HANYA untuk VM tim mitra yang telah memberi izin dalam skema peer audit.
# Pakai: ./tests/audit_scan.sh <IP-TARGET> [--no-nmap] [--no-ab]
# Env  : ALLOWED_PORTS (default "22 80 443"), AB_N (5000), AB_C (100)
set -u
TARGET="${1:-}"; [[ -n $TARGET && $TARGET != -* ]] || { sed -n '2,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2; }
shift
DO_NMAP=1; DO_AB=1
for a in "$@"; do case $a in --no-nmap) DO_NMAP=0 ;; --no-ab) DO_AB=0 ;; esac; done
[[ $TARGET =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Target tidak valid." >&2; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/docs/evidence/audit_${TARGET}_$(date +%Y%m%d_%H%M%S)"; mkdir -p "$OUT"
ALLOWED=" ${ALLOWED_PORTS:-22 80 443} "; FORBIDDEN="3306 5432 6379 8000"
AB_N="${AB_N:-5000}"; AB_C="${AB_C:-100}"
FAIL=0
pass() { printf '  [PASS] %s\n' "$*"; }
fail() { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL+1)); }
echo "=== AUDIT ${TARGET} | $(date '+%F %T') | evidence: ${OUT} ==="

if (( DO_NMAP )); then
  echo "== 1. Port & surface scan =="
  open=""
  if command -v nmap >/dev/null 2>&1; then
    nmap -p- -sV -T4 -oN "$OUT/nmap.txt" -oG "$OUT/nmap.gnmap" "$TARGET" >/dev/null 2>&1
    open=$(grep -o '[0-9]\+/open/tcp' "$OUT/nmap.gnmap" 2>/dev/null | cut -d/ -f1 | tr '\n' ' ')
    sed -n '/^PORT/,/^$/p' "$OUT/nmap.txt"
  else
    echo "  nmap tidak terpasang; fallback cek port privat saja (bash /dev/tcp)"
    for p in $FORBIDDEN 22 80 443; do
      if timeout 2 bash -c "exec 3<>/dev/tcp/${TARGET}/${p}" 2>/dev/null; then open+="$p "; fi
    done
  fi
  echo "  port terbuka: ${open:-<tidak ada>}" | tee "$OUT/open_ports.txt"
  for p in $FORBIDDEN; do
    if [[ " $open " == *" $p "* ]]; then fail "port privat ${p} terbuka ke publik (CRITICAL/HIGH)"; fi
  done
  for p in $open; do
    if [[ $ALLOWED != *" $p "* ]]; then
      case " $FORBIDDEN " in *" $p "*) ;; *) fail "port tidak sah terbuka: ${p} (unauthorized open port)" ;; esac
    fi
  done
  if (( FAIL == 0 )); then pass "hanya port yang diizinkan (${ALLOWED}) yang terbuka"; fi
fi

if (( DO_AB )); then
  echo "== 2. Stress test ApacheBench (n=${AB_N}, c=${AB_C}) =="
  if command -v ab >/dev/null 2>&1; then
    ab -n "$AB_N" -c "$AB_C" "http://${TARGET}/" > "$OUT/ab.txt" 2>&1
    failed=$(awk '/^Failed requests:/{print $3}' "$OUT/ab.txt")
    rps=$(awk '/^Requests per second:/{print $4}' "$OUT/ab.txt")
    tpr=$(awk '/^Time per request:/ && /\(mean\)$/{print $4; exit}' "$OUT/ab.txt")
    p99=$(awk '$1=="99%"{print $2}' "$OUT/ab.txt")
    echo "  Failed requests=${failed:-?}  RPS=${rps:-?}  Time/request(mean)=${tpr:-?}ms  p99=${p99:-?}ms"
    if [[ ${failed:-1} == 0 ]]; then pass "Failed requests = 0"; else fail "Failed requests = ${failed:-?}"; fi
    if awk -v v="${rps:-0}" 'BEGIN{exit !(v>500)}'; then pass "RPS ${rps} > 500"; else fail "RPS ${rps:-?} <= 500"; fi
    if awk -v v="${tpr:-999}" 'BEGIN{exit !(v<50)}'; then pass "Time per request ${tpr}ms < 50ms"; else fail "Time per request ${tpr:-?}ms >= 50ms"; fi
  else
    echo "  ab tidak terpasang (apt install apache2-utils / dnf install httpd-tools)"; FAIL=$((FAIL+1))
  fi
fi

echo "------------------------------------------"
echo "Temuan gagal: ${FAIL}  | bukti: ${OUT}"
(( FAIL == 0 ))
