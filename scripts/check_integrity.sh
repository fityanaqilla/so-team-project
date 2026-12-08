#!/usr/bin/env bash
# check_integrity.sh — verifikasi hash baseline (FIM). Dipasang ke /usr/local/bin oleh modul 06.
# Exit: 0 = utuh, 2 = perubahan terdeteksi, 3 = baseline tidak ada.
# Override untuk pengujian: BASELINE=... FIM_LOG=... ALERT_MAIL=...
set -uo pipefail
BASELINE="${BASELINE:-/var/lib/m3-fim/baseline.sha256}"
LOG="${FIM_LOG:-/var/log/m3-fim.log}"
ALERT_MAIL="${ALERT_MAIL:-}"
ts() { date '+%F %T'; }

if [[ ! -r $BASELINE ]]; then
  logger -p auth.alert -t m3-fim "[SECURITY ALERT] baseline FIM tidak ditemukan: ${BASELINE}"
  echo "$(ts) BASELINE MISSING ${BASELINE}" >> "$LOG"
  exit 3
fi
# Pastikan baseline dan direktori penyimpanannya aman.
BASELINE_DIR="$(dirname "$BASELINE")"

if [[ -L $BASELINE || ! -f $BASELINE ]]; then
  logger -p auth.alert -t m3-fim "[SECURITY ALERT] baseline bukan file biasa atau berupa symlink."
  echo "$(ts) INVALID BASELINE ${BASELINE}" >> "$LOG"
  exit 4
fi

BASELINE_UID=$(stat -c '%u' "$BASELINE") || exit 4
BASELINE_MODE=$(stat -c '%a' "$BASELINE") || exit 4
DIR_UID=$(stat -c '%u' "$BASELINE_DIR") || exit 4
DIR_MODE=$(stat -c '%a' "$BASELINE_DIR") || exit 4

if [[ $BASELINE_UID != 0 || $DIR_UID != 0 ]] ||
   (( (8#$BASELINE_MODE & 0022) != 0 )) ||
   (( (8#$DIR_MODE & 0022) != 0 )); then
  logger -p auth.alert -t m3-fim "[SECURITY ALERT] kepemilikan atau permission baseline tidak aman."
  echo "$(ts) INSECURE BASELINE PERMISSIONS ${BASELINE}" >> "$LOG"
  exit 4
fi
failed=$(sha256sum -c --quiet "$BASELINE" 2>&1); rc=$?
if (( rc != 0 )); then
  msg="[SECURITY ALERT] Perubahan file konfigurasi terdeteksi di $(hostname): $(tr '\n' ';' <<<"$failed")"
  logger -p auth.alert -t m3-fim "$msg"
  echo "$(ts) TAMPERING DETECTED: ${failed}" >> "$LOG"
  if [[ -n $ALERT_MAIL ]] && command -v mail >/dev/null 2>&1; then
    echo "$msg" | mail -s "[ALERT] FIM $(hostname)" "$ALERT_MAIL"
  fi
  exit 2
fi
echo "$(ts) OK" >> "$LOG"
exit 0
