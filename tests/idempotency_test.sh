#!/usr/bin/env bash
# tests/idempotency_test.sh — Bukti idempotensi: jalankan deploy.sh 2x, bandingkan state akhir.
# Pakai: sudo ./tests/idempotency_test.sh (hasil tersimpan di tests/evidence/)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ $EUID -eq 0 ]] || { echo "Jalankan dengan sudo." >&2; exit 1; }

OUT="$ROOT/tests/evidence"
mkdir -p "$OUT"

snapshot() {
  sha256sum /etc/nginx/conf.d/webapp.conf /etc/systemd/system/webapp.service \
            /etc/webapp/webapp.env /var/www/webapp/app.py || return 1

  id webapp
  getent group webapp
  stat -c '%n %U:%G %a' /var/www/webapp /var/www/webapp/data /var/log/webapp /etc/webapp
  systemctl is-enabled webapp nginx mariadb
  systemctl is-active webapp nginx mariadb
  ls /etc/nginx/conf.d
  grep -c . /etc/nginx/conf.d/webapp.conf

  # Pemeriksaan M3 jika konfigurasi M3 sudah mulai terpasang.
  if [[ -e /etc/systemd/system/m3-fim.service || \
        -e /etc/systemd/system/m3-fim.timer || \
        -e /usr/local/bin/check_integrity.sh || \
        -e /etc/sysctl.d/90-m3-hardening.conf ]]; then

    sha256sum /etc/logrotate.d/stack /usr/local/bin/check_integrity.sh \
              /etc/systemd/system/m3-fim.service \
              /etc/systemd/system/m3-fim.timer \
              /etc/sysctl.d/90-m3-hardening.conf \
              /etc/systemd/journald.conf.d/99-m3.conf || return 1

    ls /etc/ssh/sshd_config.d || return 1
    systemctl is-active m3-fim.timer || return 1
  fi
}

echo "=== Run #1 ==="
"$ROOT/deploy.sh" 2>&1 | tee "$OUT/run1.log"
RC1=${PIPESTATUS[0]}
snapshot > "$OUT/state1.txt" 2>&1
SNAP1=$?

echo "=== Run #2 ==="
"$ROOT/deploy.sh" 2>&1 | tee "$OUT/run2.log"
RC2=${PIPESTATUS[0]}
snapshot > "$OUT/state2.txt" 2>&1
SNAP2=$?

echo "-----------------------------------------"
echo "Exit code run #1: $RC1 | run #2: $RC2"

if [[ $RC1 -eq 0 && $RC2 -eq 0 && $SNAP1 -eq 0 && $SNAP2 -eq 0 ]] \
   && diff -u "$OUT/state1.txt" "$OUT/state2.txt"; then
  echo "[PASS] Idempoten: kedua eksekusi sukses dan state akhir identik."
else
  echo "[FAIL] Terdapat error atau perbedaan state antar eksekusi."
  exit 1
fi
