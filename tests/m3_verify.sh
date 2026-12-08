#!/usr/bin/env bash
# tests/m3_verify.sh — Self-check pertahanan Milestone 3 (memetakan rubrik Network Hardening & Ketahanan Chaos).
# Pakai: sudo ./tests/m3_verify.sh      (exit 0 bila semua lulus)
set -u
PASS=0; FAIL=0
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then printf '  [PASS] %s\n' "$d"; PASS=$((PASS+1)); else printf '  [FAIL] %s\n' "$d"; FAIL=$((FAIL+1)); fi; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SSH_PORT=22; APP_PORT=8000
if [[ -r $ROOT/.env ]]; then
  v=$(grep -E '^SSH_PORT=' "$ROOT/.env" | head -n1 | cut -d= -f2 | tr -d '"' || true); SSH_PORT=${v:-22}
  v=$(grep -E '^APP_PORT=' "$ROOT/.env" | head -n1 | cut -d= -f2 | tr -d '"' || true); APP_PORT=${v:-8000}
fi
ADDRS=$(ss -H -tln 2>/dev/null | awk '{print $4}')
SSHD_EFF=$(sshd -T 2>/dev/null || true)

loopback_only() {   # loopback_only PORT : ada di 127.0.0.1 dan TIDAK di antarmuka publik
  grep -q "^127\.0\.0\.1:$1\$" <<<"$ADDRS" && ! grep -Eq "^(\*|0\.0\.0\.0|\[::\]):$1\$" <<<"$ADDRS"
}
not_public() { ! grep -Eq "^(\*|0\.0\.0\.0|\[::\]):$1\$" <<<"$ADDRS"; }
restart_le_5s() {
  local v; v=$(systemctl show -p RestartUSec --value webapp.service)
  if [[ $v =~ ^([0-9]+)s$ ]]; then (( BASH_REMATCH[1] <= 5 )); elif [[ $v =~ ms$ ]]; then true; else false; fi
}
restart_always() { [[ $(systemctl show -p Restart --value "$1.service") == always ]]; }
perm_le() { [[ -e $1 ]] && (( 8#$(stat -c %a "$1") <= 8#$2 )); }
no_world_writable() { [[ -z $(find /etc -xdev -type f -perm -0002 2>/dev/null) ]]; }
legacy_off() { ! systemctl is-active telnet.socket rsh.socket rexec.socket tftp.socket avahi-daemon.service 2>/dev/null | grep -qx active; }
fw_no_db() { ! firewall-cmd --zone=public --list-ports 2>/dev/null | grep -Eq '(3306|5432|6379)'; }
ufw_no_db() { ! ufw status 2>/dev/null | grep -Eq '^(3306|5432|6379)'; }
ufw_active() { ufw status 2>/dev/null | grep -q '^Status: active'; }
nginx_friendly() { nginx -T 2>/dev/null | grep -q '@unavailable'; }
no_root_pw() { ! grep -qi '^permitrootlogin yes' <<<"$SSHD_EFF"; }
pw_off() { grep -qi '^passwordauthentication no' <<<"$SSHD_EFF"; }

echo "== Network hardening (25 poin) =="
check "perintah ss tersedia & daftar listener terbaca (anti false-pass)" test -n "$ADDRS"
check "MariaDB 3306 hanya di loopback" loopback_only 3306
check "backend ${APP_PORT} hanya di loopback" loopback_only "$APP_PORT"
for p in 5432 6379; do check "port ${p} tidak terbuka publik" not_public "$p"; done
unauth=$(grep -E '^(\*|0\.0\.0\.0|\[::\]):' <<<"$ADDRS" | sed 's/.*://' | sort -un | grep -Evx "${SSH_PORT}|80|443" | tr '\n' ' ' || true)
check "zero unauthorized open ports (di luar ${SSH_PORT}/80/443)${unauth:+ -> $unauth}" test -z "$unauth"
if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
  check "firewalld public tidak membuka 3306/5432/6379" fw_no_db
elif command -v ufw >/dev/null 2>&1; then
  check "ufw aktif" ufw_active
  check "ufw tidak mengizinkan 3306/5432/6379" ufw_no_db
fi
check "SSH PasswordAuthentication = no" pw_off
check "SSH PermitRootLogin bukan 'yes'" no_root_pw
check "permission /etc/sudoers <= 440" perm_le /etc/sudoers 440
check "permission /etc/shadow <= 640" perm_le /etc/shadow 640
check "tidak ada berkas world-writable di /etc" no_world_writable
check "legacy service (telnet/rsh/tftp/avahi) tidak aktif" legacy_off

echo "== Ketahanan chaos (25 poin) =="
for u in webapp nginx mariadb; do check "${u}: Restart=always" restart_always "$u"; done
check "webapp RestartSec <= 5s" restart_le_5s
check "FIM: check_integrity.sh terpasang" test -x /usr/local/bin/check_integrity.sh
check "FIM: baseline ada & permission <= 600" perm_le /var/lib/m3-fim/baseline.sha256 600
check "FIM: timer m3-fim.timer aktif" systemctl is-active --quiet m3-fim.timer
check "FIM: verifikasi saat ini utuh" /usr/local/bin/check_integrity.sh
check "logrotate valid (/etc/logrotate.d/stack)" logrotate -d /etc/logrotate.d/stack
check "journald dibatasi (SystemMaxUse)" test -f /etc/systemd/journald.conf.d/99-m3.conf
check "nginx: 502/504 -> 503 JSON ramah" nginx_friendly

echo "------------------------------------------"
echo "Hasil: ${PASS} lulus, ${FAIL} gagal"
[[ $FAIL -eq 0 ]]
