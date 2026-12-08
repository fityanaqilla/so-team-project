#!/usr/bin/env bash
# 06 — Ketahanan & audit trail (Milestone 3). Idempoten.
# Cakupan: File Integrity Monitoring (sha256 + systemd timer), logrotate 30 hari,
#          batas ukuran journald, dan kebijakan auto-restart untuk nginx & mariadb.
# Pakai mandiri:  sudo scripts/06_setup_resilience.sh
#                 sudo scripts/06_setup_resilience.sh --rebaseline   # setelah perubahan konfigurasi SAH

FIM_DIR="/var/lib/m3-fim"
FIM_BASELINE="${FIM_DIR}/baseline.sha256"
FIM_BIN="/usr/local/bin/check_integrity.sh"

_fim_targets() {  # cetak satu path per baris (hanya yang ada)
  local cnf_dir f
  case ${PKG_FAMILY:-debian} in
    rhel) cnf_dir="/etc/my.cnf.d" ;;
    *)    cnf_dir="/etc/mysql/mariadb.conf.d" ;;
  esac
  for f in /etc/passwd /etc/group /etc/shadow /etc/gshadow /etc/sudoers \
           /etc/ssh/sshd_config /etc/ssh/sshd_config.d/00-m3-hardening.conf \
           /etc/nginx/nginx.conf /etc/nginx/conf.d/webapp.conf \
           "/etc/systemd/system/${SERVICE_NAME}" "$APP_ENV_FILE" \
           "${cnf_dir}/99-webapp-hardening.cnf"; do
    if [[ -f $f ]]; then printf '%s\n' "$f"; fi
  done
}

build_fim_baseline() {
  local files=() f
  while IFS= read -r f; do files+=("$f"); done < <(_fim_targets)
  (( ${#files[@]} > 0 )) || die "Tidak ada berkas target FIM yang ditemukan."
  install -d -m 0700 "$FIM_DIR"
  sha256sum "${files[@]}" > "${FIM_BASELINE}.tmp"
  chmod 0600 "${FIM_BASELINE}.tmp"
  mv -f "${FIM_BASELINE}.tmp" "$FIM_BASELINE"
  log_ok "  Baseline FIM: ${#files[@]} berkas -> ${FIM_BASELINE}"
}

_setup_fim() {
  install_if_changed "${SCRIPTS_DIR}/check_integrity.sh" "$FIM_BIN" 0750 root:root

  if [[ -f $FIM_BASELINE ]]; then
    local check_output

    if check_output=$(sha256sum -c "$FIM_BASELINE" 2>&1); then
      log_ok "  Baseline FIM cocok; baseline lama dipertahankan."
    else
      log_warn "  Perubahan terdeteksi pada baseline FIM:"
      while IFS= read -r line; do
        log_warn "    ${line}"
      done <<<"$check_output"

      die "Baseline FIM tidak cocok. Periksa perubahan sebelum menggunakan --rebaseline."
    fi
  else
    log_info "  Baseline FIM belum tersedia; membuat baseline pertama."
    build_fim_baseline
  fi

  local mail_q
  mail_q=$(systemd_quote "${ALERT_EMAIL:-}")
  write_managed_file /etc/default/m3-fim 0640 root:root "ALERT_MAIL=${mail_q}"

  local changed=0
  write_managed_file /etc/systemd/system/m3-fim.service 0644 root:root '[Unit]
Description=Verifikasi integritas berkas konfigurasi (FIM, Milestone 3)

[Service]
Type=oneshot
EnvironmentFile=-/etc/default/m3-fim
ExecStart=/usr/local/bin/check_integrity.sh'
  if [[ $FILE_CHANGED -eq 1 ]]; then changed=1; fi

  write_managed_file /etc/systemd/system/m3-fim.timer 0644 root:root '[Unit]
Description=Jalankan FIM setiap jam

[Timer]
OnCalendar=hourly
Persistent=true

[Install]
WantedBy=timers.target'
  if [[ $FILE_CHANGED -eq 1 ]]; then changed=1; fi

  if [[ $changed -eq 1 ]]; then
    systemctl daemon-reload
  fi

  systemctl enable --now m3-fim.timer >/dev/null
  log_ok "  FIM aktif: timer m3-fim.timer (tiap jam)"
}
_setup_logrotate() {
  local lr='# Dikelola oleh scripts/06_setup_resilience.sh (Milestone 3)
/var/log/webapp/*.log {
    daily
    missingok
    rotate 30
    compress
    delaycompress
    notifempty
    copytruncate
    su webapp webapp
}

/var/log/m3-fim.log {
    weekly
    missingok
    rotate 8
    compress
    notifempty
}'
  # Paket nginx (Debian & RHEL) sudah membawa /etc/logrotate.d/nginx; jangan menduplikasi stanza-nya
  # (logrotate menolak entri ganda). Rotasi nginx mengikuti kebijakan paket.
  if [[ ! -f /etc/logrotate.d/nginx ]]; then
    lr+='

/var/log/nginx/*.log {
    daily
    missingok
    rotate 30
    compress
    delaycompress
    notifempty
    sharedscripts
    postrotate
        /usr/bin/systemctl reload nginx >/dev/null 2>&1 || true
    endscript
}'
  fi
  write_managed_file /etc/logrotate.d/stack 0644 root:root "$lr"
  if command -v logrotate >/dev/null 2>&1; then
    logrotate -d /etc/logrotate.d/stack >/dev/null 2>&1 \
      || log_warn "  logrotate -d melaporkan masalah — periksa: logrotate -d /etc/logrotate.d/stack"
  fi
  log_ok "  logrotate: retensi 30 hari (webapp), kompresi gzip"
}

_setup_journald_limit() {
  write_managed_file /etc/systemd/journald.conf.d/99-m3.conf 0644 root:root '[Journal]
SystemMaxUse=200M
MaxRetentionSec=1month'
  if [[ $FILE_CHANGED -eq 1 ]]; then
    systemctl restart systemd-journald || log_warn "  restart journald gagal"
  fi
  log_ok "  journald dibatasi 200M (mencegah log memenuhi disk)"
}

_setup_restart_policies() {
  local unit changed=0 listed
  for unit in nginx mariadb; do
    listed=$(systemctl list-unit-files --no-legend "${unit}.service" 2>/dev/null || true)
    [[ -n $listed ]] || continue
    write_managed_file "/etc/systemd/system/${unit}.service.d/10-m3-restart.conf" 0644 root:root '[Unit]
StartLimitIntervalSec=60
StartLimitBurst=10

[Service]
Restart=always
RestartSec=2s'
    if [[ $FILE_CHANGED -eq 1 ]]; then changed=1; fi
  done
  if [[ $changed -eq 1 ]]; then systemctl daemon-reload; fi
  log_ok "  Restart=always (RestartSec=2s) untuk nginx & mariadb"
}

setup_resilience() {
  if [[ ${1:-} == --rebaseline ]]; then
    if [[ -f $FIM_BASELINE ]]; then
      local backup="${FIM_BASELINE}.bak.$(date +%Y%m%d-%H%M%S)"
      cp -a -- "$FIM_BASELINE" "$backup" \
        || die "Gagal mencadangkan baseline lama."
      log_ok "  Backup baseline lama: ${backup}"
    fi

    build_fim_baseline
    return 0
  fi

  log_info "[06] FIM, logrotate, journald, restart policy (Milestone 3)..."
  _setup_fim
  _setup_logrotate
  _setup_journald_limit
  _setup_restart_policies

  if "$FIM_BIN"; then
    log_ok "[06] Selesai. FIM: baseline cocok."
  else
    die "FIM melaporkan perbedaan tepat setelah baseline dibuat; periksa ${FIM_DIR} dan /var/log/m3-fim.log"
  fi
}
