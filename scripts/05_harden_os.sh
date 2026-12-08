#!/usr/bin/env bash
# 05 — OS hardening otomatis (Milestone 3). Idempoten.
# Cakupan: legacy service, permission berkas sensitif, akun sistem, sysctl jaringan,
#          SSH key-only (aman dari lockout), dan VERIFIKASI isolasi database.
# Pakai mandiri: sudo scripts/05_harden_os.sh   (SSH_KEY_ONLY dibaca dari .env)

_harden_legacy_services() {
  command -v systemctl >/dev/null 2>&1 || return 0
  local svc listed
  for svc in telnet.socket rsh.socket rexec.socket rlogin.socket tftp.socket tftp.service \
             avahi-daemon.socket avahi-daemon.service; do
    listed=$(systemctl list-unit-files --no-legend "$svc" 2>/dev/null || true)
    [[ -n $listed ]] || continue
    if systemctl is-enabled --quiet "$svc" 2>/dev/null || systemctl is-active --quiet "$svc" 2>/dev/null; then
      systemctl disable --now "$svc" >/dev/null 2>&1 || true
      log_info "  legacy service dinonaktifkan: ${svc}"
    fi
  done
}

_harden_permissions() {
  local entry path mode grp
  # shadow/gshadow: 0640 bila grup 'shadow' (Debian/Ubuntu, agar helper PAM tetap bekerja), selain itu 0600
  for path in /etc/shadow /etc/gshadow; do
    [[ -e $path ]] || continue
    grp=$(stat -c '%G' "$path")
    mode=0600; if [[ $grp == shadow ]]; then mode=0640; fi
    chmod "$mode" "$path"
  done
  for entry in /etc/ssh/sshd_config:0600 /etc/passwd:0644 /etc/group:0644 \
               /etc/sudoers:0440 /etc/sudoers.d:0750; do
    path=${entry%%:*}; mode=${entry##*:}
    if [[ -e $path ]]; then chmod "$mode" "$path"; fi
  done

  # Berkas konfigurasi world-writable (mis. 777) dicabut hak tulis 'others'-nya
  local ww f
  ww=$(find /etc -xdev -type f -perm -0002 2>/dev/null || true)
  if [[ -n $ww ]]; then
    while IFS= read -r f; do
      chmod o-w "$f"
      log_warn "  world-writable dicabut: ${f}"
    done <<<"$ww"
  fi
  log_info "  permission berkas sensitif ditegakkan"
}

_lock_system_accounts() {
  local user
  for user in bin daemon adm lp sync shutdown halt mail operator games ftp; do
    if id "$user" >/dev/null 2>&1; then
      passwd -l "$user" >/dev/null 2>&1 || true
    fi
  done
  log_info "  akun sistem tidak aktif dikunci"
}

_harden_sysctl() {
  command -v sysctl >/dev/null 2>&1 || return 0
  local conf=/etc/sysctl.d/90-m3-hardening.conf
  write_managed_file "$conf" 0644 root:root '# Dikelola oleh scripts/05_harden_os.sh (Milestone 3)
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.log_martians = 1'
  if [[ $FILE_CHANGED -eq 1 ]]; then
    sysctl -q -p "$conf" >/dev/null 2>&1 || log_warn "  sebagian parameter sysctl tidak dapat diterapkan di lingkungan ini"
    log_info "  sysctl jaringan diterapkan"
  fi
}

_harden_ssh() {
  local mode=${SSH_KEY_ONLY:-auto}
  if [[ $mode == false ]]; then
    log_warn "  SSH_KEY_ONLY=false — hardening SSH dilewati."
    return 0
  fi
  local sshd_bin dropin=/etc/ssh/sshd_config.d/00-m3-hardening.conf have_key=0 f eff
  sshd_bin=$(command -v sshd || true); sshd_bin=${sshd_bin:-/usr/sbin/sshd}
  if [[ ! -x $sshd_bin ]]; then
    log_warn "  sshd tidak terpasang — hardening SSH dilewati."
    return 0
  fi
  for f in /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys; do
    if [[ -s $f ]]; then have_key=1; fi
  done
  if [[ $mode == auto && $have_key -eq 0 ]]; then
    log_warn "  Tidak ada authorized_keys -> SSH key-only DILEWATI agar tidak terkunci."
    log_warn "  Pasang public key (ssh-copy-id) lalu jalankan ulang, atau set SSH_KEY_ONLY=true."
    return 0
  fi
  if ! grep -Eqs '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config; then
    log_warn "  sshd_config tanpa 'Include sshd_config.d' — terapkan PasswordAuthentication no secara manual."
    return 0
  fi
  mkdir -p /etc/ssh/sshd_config.d /run/sshd
  # Prefix 00- agar menang atas 50-cloud-init.conf (OpenSSH memakai nilai pertama yang dibaca).
  write_managed_file "$dropin" 0644 root:root '# Dikelola oleh scripts/05_harden_os.sh (Milestone 3)
PasswordAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
PermitRootLogin prohibit-password
PermitEmptyPasswords no
MaxAuthTries 3
X11Forwarding no'
  if [[ $FILE_CHANGED -eq 1 ]]; then
    if "$sshd_bin" -t 2>/dev/null; then
      systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
      log_ok "  SSH key-only diterapkan (sesi yang sedang berjalan tidak terputus)."
    else
      rm -f "$dropin"
      log_warn "  sshd -t gagal; konfigurasi SSH dibatalkan (rollback)."
      return 0
    fi
  fi
  eff=$("$sshd_bin" -T 2>/dev/null || true)
  if grep -qi '^passwordauthentication yes' <<<"$eff"; then
    log_warn "  PasswordAuthentication masih 'yes' — ada override lain di sshd_config.d?"
  fi
}

# Verifikasi bahwa database/backend tidak mendengarkan di antarmuka publik.
_verify_isolation() {
  local port ports out bad fw_out p s bad_ports=0
  # Fail-closed: tanpa 'ss' verifikasi mustahil, jangan dianggap lolos.
  command -v ss >/dev/null 2>&1 || die "Perintah 'ss' (paket iproute2) tidak ditemukan; isolasi tidak dapat diverifikasi."
  out=$(ss -H -tln) || die "Gagal membaca daftar port listening (ss)."
  ports=(3306 5432 6379 "${APP_PORT:-8000}")
  for port in "${ports[@]}"; do
  bad=$(awk -v port="$port" '
    {
      endpoint = $4
      if (endpoint !~ (":" port "$")) next

      address = endpoint
      sub(/:[0-9]+$/, "", address)
      gsub(/^\[|\]$/, "", address)

      if (address ~ /^127\./ || address == "::1") next
      print endpoint
    }
  ' <<<"$out")

  if [[ -n $bad ]]; then
    log_error "  Port ${port} listen di alamat NON-loopback: ${bad//$'\n'/ }"
    bad_ports=1
  fi
done
  (( bad_ports == 0 )) || die "Isolasi gagal: layanan privat terekspos. Periksa bind-address / konfigurasi aplikasi."
  log_ok "  Isolasi OK: 3306/5432/6379/${APP_PORT:-8000} tidak terekspos di antarmuka publik."

  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    for p in 3306/tcp 5432/tcp 6379/tcp "${APP_PORT:-8000}/tcp"; do
      if firewall-cmd --zone=public --query-port="$p" >/dev/null 2>&1; then
        firewall-cmd --zone=public --remove-port="$p" >/dev/null
        firewall-cmd --permanent --zone=public --remove-port="$p" >/dev/null
        log_warn "  firewalld: port ${p} dicabut dari zona public"
      fi
    done
    for s in mysql mariadb postgresql redis; do
      if firewall-cmd --zone=public --query-service="$s" >/dev/null 2>&1; then
        firewall-cmd --zone=public --remove-service="$s" >/dev/null
        firewall-cmd --permanent --zone=public --remove-service="$s" >/dev/null
        log_warn "  firewalld: service ${s} dicabut dari zona public"
      fi
    done
  elif command -v ufw >/dev/null 2>&1; then
    fw_out=$(ufw status 2>/dev/null || true)
    if grep -Eq '^(3306|5432|6379|'"${APP_PORT:-8000}"')(/tcp)?[[:space:]]+ALLOW' <<<"$fw_out"; then
      log_warn "  ufw masih mengizinkan port DB/backend; hapus dengan: ufw delete allow <port>"
    fi
  fi
}

harden_os() {
  log_info "[05] OS hardening & verifikasi isolasi (Milestone 3)..."
  _harden_legacy_services
  _harden_permissions
  _lock_system_accounts
  _harden_sysctl
  _harden_ssh
  _verify_isolation
  log_ok "[05] Selesai."
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  # shellcheck source=scripts/lib.sh
  source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
  enable_strict_mode
  [[ $EUID -eq 0 ]] || die "Jalankan sebagai root."
  TMP_DIR=$(mktemp -d)
  detect_distro
  load_env
  harden_os
fi
