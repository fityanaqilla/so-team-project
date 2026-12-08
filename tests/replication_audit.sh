#!/usr/bin/env bash
# tests/replication_audit.sh — Replication audit di VM BERSIH: ukur durasi deploy & deteksi prompt manual.
# Pakai (di VM bersih, dari root repo): sudo ./tests/replication_audit.sh
# stdin dialihkan ke /dev/null: prompt interaktif apa pun akan gagal/menggantung -> terdeteksi.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ $EUID -eq 0 ]] || { echo "Jalankan dengan sudo." >&2; exit 1; }
OUT="$ROOT/docs/evidence"; mkdir -p "$OUT"; LOGF="$OUT/replication_$(date +%Y%m%d_%H%M%S).log"
[[ -f $ROOT/.env ]] || "$ROOT/deploy.sh" --init-env
t0=$(date +%s)
timeout 1200 "$ROOT/deploy.sh" < /dev/null > "$LOGF" 2>&1; rc=$?
dt=$(( $(date +%s) - t0 ))
echo "deploy.sh exit=${rc} durasi=${dt}s log=${LOGF}"
if grep -Eqi '\[(y/n|Y/n)\]|press (enter|any key)|\(yes/no\)|password for' "$LOGF"; then echo "[FAIL] indikasi prompt manual di log"; exit 1; fi
if (( rc == 124 )); then echo "[FAIL] deploy melebihi 20 menit (kemungkinan menunggu input)"; exit 1; fi
(( rc == 0 )) || { echo "[FAIL] deploy gagal"; exit 1; }
echo "[PASS] deploy otomatis tanpa intervensi manual (${dt}s)"
"$ROOT/tests/health_check.sh" | tee -a "$LOGF"; exit "${PIPESTATUS[0]}"
