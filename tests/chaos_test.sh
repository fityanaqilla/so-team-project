#!/usr/bin/env bash
# tests/chaos_test.sh — Chaos fault injection (Milestone 3). DESTRUKTIF: hanya jalankan di VM uji.
# Pakai:  sudo ./tests/chaos_test.sh --yes [--scenario backend|db|nginx|disk|fim|creds|all]
# Env  :  URL (default http://127.0.0.1), MAX_RECOVERY detik (default 10), DISK_MB (default 200)
# Log bukti tersimpan di docs/evidence/chaos_<waktu>.log
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
URL="${URL:-http://127.0.0.1}"
MAX_RECOVERY="${MAX_RECOVERY:-10}"
DISK_MB="${DISK_MB:-200}"
SCENARIO="all"; YES=0
while (( $# )); do
  case $1 in
    --yes) YES=1 ;;
    --scenario) SCENARIO=${2:-all}; shift ;;
    -h|--help) sed -n '2,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Opsi tidak dikenal: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ $EUID -eq 0 ]] || { echo "Jalankan dengan sudo." >&2; exit 1; }
(( YES )) || { echo "Skrip ini mematikan proses & mengisi disk. Tambahkan --yes jika ini VM uji." >&2; exit 1; }

EVID="$ROOT/docs/evidence"; mkdir -p "$EVID"
LOGF="$EVID/chaos_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "$LOGF") 2>&1

PASS=0; FAIL=0; WARN=0
pass() { printf '  [PASS] %s\n' "$*"; PASS=$((PASS+1)); }
fail() { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL+1)); }
warn() { printf '  [WARN] %s\n' "$*"; WARN=$((WARN+1)); }
hdr()  { printf '\n== %s ==\n' "$*"; }
now_ms() { echo $(( $(date +%s%N) / 1000000 )); }
fmt_ms() { printf '%d.%03ds' $(( $1 / 1000 )) $(( $1 % 1000 )); }
http_code() { curl -s -o "${2:-/dev/null}" -w '%{http_code}' --max-time 5 "$URL$1" 2>/dev/null || echo 000; }
main_pid() { systemctl show -p MainPID --value "$1" 2>/dev/null; }

# Tunggu sampai unit $1 aktif dengan MainPID berbeda dari $2; cetak ms yang berlalu. Batas 30 dtk.
wait_restart() {
  local unit=$1 old=$2 t0=$3 pid
  while (( $(now_ms) - t0 < 30000 )); do
    pid=$(main_pid "$unit")
    if systemctl is-active --quiet "$unit" && [[ $pid =~ ^[0-9]+$ && $pid -gt 0 && $pid != "$old" ]]; then
      echo $(( $(now_ms) - t0 )); return 0
    fi
    sleep 0.2
  done
  return 1
}
wait_http() {  # wait_http PATH KODE t0 -> ms
  local path=$1 want=$2 t0=$3
  while (( $(now_ms) - t0 < 40000 )); do
    [[ $(http_code "$path") == "$want" ]] && { echo $(( $(now_ms) - t0 )); return 0; }
    sleep 0.3
  done
  return 1
}

s_backend() {
  hdr "Skenario 1 — kill -9 backend (webapp.service)"
  systemctl is-active --quiet webapp.service || { fail "webapp.service tidak aktif sebelum uji"; return; }
  local old t0 ms http
  old=$(main_pid webapp.service); t0=$(now_ms)
  kill -9 "$old"
  if ms=$(wait_restart webapp.service "$old" "$t0"); then
    echo "  proses baru aktif setelah $(fmt_ms "$ms") (PID ${old} -> $(main_pid webapp.service))"
    if (( ms <= MAX_RECOVERY * 1000 )); then pass "systemd memulihkan backend <= ${MAX_RECOVERY}s"; else fail "pemulihan ${ms}ms melebihi ${MAX_RECOVERY}s"; fi
    if (( ms > 5000 )); then warn "melebihi target ideal 5 detik (slide kriteria sukses)"; fi
  else
    fail "backend tidak pulih dalam 30 detik"; return
  fi
  if http=$(wait_http /health 200 "$t0"); then pass "layanan siap kembali via nginx (HTTP 200) setelah $(fmt_ms "$http")"; else fail "/health tidak kembali 200"; fi
}

s_db() {
  hdr "Skenario 2 — kill -9 MariaDB (failure containment)"
  systemctl is-active --quiet mariadb || { fail "mariadb tidak aktif sebelum uji"; return; }
  local old t0 body=/tmp/m3_body.$$ code ms http
  old=$(main_pid mariadb); t0=$(now_ms)
  pkill -9 -x mariadbd 2>/dev/null || pkill -9 -x mysqld 2>/dev/null || kill -9 "$old"
  sleep 1
  code=$(http_code /health "$body")
  echo "  GET /health saat DB mati -> HTTP ${code}: $(head -c 200 "$body" 2>/dev/null)"
  if [[ $code == 503 ]]; then pass "aplikasi/nginx merespons 503 terkontrol"; else fail "diharapkan 503, dapat ${code}"; fi
  if grep -Eqi 'traceback|pymysql|exception|\.py"|mysql' "$body" 2>/dev/null; then fail "respons membocorkan detail internal (stack trace/driver)"; else pass "tidak ada stack trace/detail internal di respons"; fi
  if [[ $(http_code /whoami) == 200 ]]; then pass "backend & nginx tetap hidup (kegagalan DB terisolasi)"; else fail "backend ikut lumpuh saat DB mati"; fi
  if ms=$(wait_restart mariadb "$old" "$t0"); then
    echo "  MariaDB aktif kembali setelah $(fmt_ms "$ms")"
    pass "MariaDB auto-restart oleh systemd"
    if http=$(wait_http /health 200 "$t0"); then pass "/health kembali 200 setelah $(fmt_ms "$http")"; else fail "/health tidak pulih setelah DB kembali"; fi
  else
    fail "MariaDB tidak auto-restart dalam 30 dtk (jalankan modul 06 untuk Restart=always)"
    systemctl start mariadb
  fi
  rm -f "$body"
}

s_nginx() {
  hdr "Skenario 3 — kill -9 nginx (gateway)"
  systemctl is-active --quiet nginx || { fail "nginx tidak aktif sebelum uji"; return; }
  local old t0 ms
  old=$(main_pid nginx); t0=$(now_ms)
  kill -9 "$old"
  if ms=$(wait_restart nginx "$old" "$t0"); then
    echo "  nginx aktif kembali setelah $(fmt_ms "$ms")"
    if (( ms <= MAX_RECOVERY * 1000 )); then pass "nginx auto-restart <= ${MAX_RECOVERY}s"; else fail "pemulihan nginx ${ms}ms"; fi
    if wait_http / 200 "$t0" >/dev/null; then pass "port 80 melayani kembali (HTTP 200)"; else fail "port 80 tidak melayani setelah restart"; fi
  else
    fail "nginx tidak pulih (Restart= belum diatur?)"; systemctl start nginx
  fi
}

s_disk() {
  hdr "Skenario 4 — tekanan disk (${DISK_MB}MB, aman) + logrotate/journald"
  local dir=/var/log/m3-chaos avail size=$DISK_MB
  avail=$(df -Pm /var/log | awk 'NR==2{print $4}')
  if (( avail < size * 2 )); then size=$(( avail / 2 )); warn "ruang bebas ${avail}MB; ukuran uji diturunkan ke ${size}MB"; fi
  mkdir -p "$dir"
  trap 'rm -rf "$dir"' RETURN
  if fallocate -l "${size}M" "$dir/fill.img" 2>/dev/null || dd if=/dev/zero of="$dir/fill.img" bs=1M count="$size" status=none 2>/dev/null; then
    echo "  berkas ${size}MB dibuat; ruang bebas kini $(df -Pm /var/log | awk 'NR==2{print $4}')MB"
  else
    fail "gagal membuat berkas tekanan disk"; return
  fi
  for u in webapp nginx mariadb; do
    if systemctl is-active --quiet "$u"; then pass "$u tetap aktif saat tekanan disk"; else fail "$u mati saat tekanan disk"; fi
  done
  if [[ $(http_code /health) == 200 ]]; then pass "aplikasi tetap melayani (HTTP 200)"; else fail "aplikasi tidak sehat saat tekanan disk"; fi
  if logrotate -d /etc/logrotate.d/stack >/dev/null 2>&1; then pass "konfigurasi logrotate valid"; else fail "logrotate -d gagal"; fi
  if [[ -f /etc/systemd/journald.conf.d/99-m3.conf ]]; then pass "batas ukuran journald terpasang (SystemMaxUse=200M)"; else fail "batas journald belum terpasang"; fi
  journalctl --vacuum-size=200M >/dev/null 2>&1 && pass "journalctl --vacuum-size berjalan"
}

s_fim() {
  hdr "Skenario 5 — File Integrity Monitoring mendeteksi perubahan"
  local tmp; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' RETURN
  printf 'config=asli\n' > "$tmp/target.conf"
  sha256sum "$tmp/target.conf" > "$tmp/baseline.sha256"
  local bin=/usr/local/bin/check_integrity.sh
  [[ -x $bin ]] || bin="$ROOT/scripts/check_integrity.sh"
  BASELINE="$tmp/baseline.sha256" FIM_LOG="$tmp/fim.log" "$bin"; local rc0=$?
  if (( rc0 == 0 )); then pass "berkas utuh -> exit 0"; else fail "baseline utuh malah exit ${rc0}"; fi
  printf 'config=DIUBAH-PENYUSUP\n' > "$tmp/target.conf"
  BASELINE="$tmp/baseline.sha256" FIM_LOG="$tmp/fim.log" "$bin"; local rc1=$?
  if (( rc1 == 2 )); then pass "perubahan terdeteksi -> exit 2"; else fail "perubahan tidak terdeteksi (exit ${rc1})"; fi
  sleep 1
  if journalctl -t m3-fim --since "-2min" --no-pager 2>/dev/null | grep -q 'SECURITY ALERT'; then pass "alert masuk syslog/journal (auth.alert)"; else warn "alert tidak ditemukan di journal (cek: journalctl -t m3-fim)"; fi
  if systemctl is-active --quiet m3-fim.timer; then pass "timer m3-fim.timer aktif (pemeriksaan tiap jam)"; else fail "m3-fim.timer tidak aktif"; fi
}

s_creds() {
  hdr "Skenario 6 — password database tidak bocor di log"
  local envf=/etc/webapp/webapp.env pw
  [[ -r $envf ]] || { warn "$envf tidak ada; dilewati"; return; }
  pw=$(sed -n 's/^DB_PASS="\(.*\)"$/\1/p' "$envf" | sed -e 's/\\"/"/g' -e 's/\\\\/\\/g')
  [[ -n $pw ]] || { warn "DB_PASS tidak terbaca; dilewati"; return; }
  local leaked=0 d
  for d in /var/log/webapp /var/log/nginx; do
    if [[ -d $d ]] && grep -rF -f <(printf '%s\n' "$pw") "$d" >/dev/null 2>&1; then leaked=1; echo "  bocor di: $d"; fi
  done
  if journalctl -u webapp -u nginx -u mariadb --no-pager 2>/dev/null | grep -F -f <(printf '%s\n' "$pw") >/dev/null 2>&1; then leaked=1; echo "  bocor di: journald"; fi
  if ps -eo args | grep -F -f <(printf '%s\n' "$pw") >/dev/null 2>&1; then leaked=1; echo "  bocor di: daftar proses (ps)"; fi
  if (( leaked == 0 )); then pass "password DB tidak ditemukan di log aplikasi/nginx/journald/ps"; else fail "password DB bocor"; fi
  if command -v ausearch >/dev/null 2>&1; then
    local avc; avc=$(ausearch -m avc -ts recent 2>/dev/null | grep -c 'type=AVC' || true)
    echo "  SELinux AVC baru-baru ini: ${avc:-0}"
  fi
}

echo "=== CHAOS TEST $(date '+%F %T') | host $(hostname) | URL ${URL} ==="
case $SCENARIO in
  backend) s_backend ;; db) s_db ;; nginx) s_nginx ;; disk) s_disk ;; fim) s_fim ;; creds) s_creds ;;
  all) s_backend; s_db; s_nginx; s_disk; s_fim; s_creds ;;
  *) echo "Skenario tidak dikenal: $SCENARIO" >&2; exit 2 ;;
esac

echo
echo "------------------------------------------"
echo "Hasil: ${PASS} lulus, ${FAIL} gagal, ${WARN} peringatan  | log: ${LOGF}"
(( FAIL == 0 ))
