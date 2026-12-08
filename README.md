# Enterprise Multi-Tier Web Stack — UK5 Milestone 2

Praktikum Sistem Operasi · Sekolah Vokasi UNS
Otomasi penuh stack **Nginx → Backend Python (systemd) → MariaDB** dengan satu perintah, idempoten, dan di-sandbox.

> **Anggota tim:** _(21116152610032 Fairuz Zharifah, 21116152610034 Fityan Aqilla Achmad, 21116152610040 M .Hammam Nafis Irawan, 21116152610044 Muhamad Alvin Hidayat)_ · **Kelas/Kelompok:** _(Kelas B/Kelompok 5)_

## Arsitektur

```mermaid
flowchart TD
    C[Internet / Public Client] -- "TCP 80/443" --> N
    subgraph Server
      N["Tier 1: Nginx Reverse Proxy<br/>(0.0.0.0:80)"]
      A["Tier 2: webapp.service (Python)<br/>user webapp, sandboxed<br/>127.0.0.1:8000"]
      D[("Tier 3: MariaDB<br/>127.0.0.1:3306")]
      N -- "HTTP loopback + X-Real-IP" --> A
      A -- "TCP loopback" --> D
    end
```

```
[ Client ] --80/443--> [ Nginx ] --127.0.0.1:8000--> [ webapp.service ] --127.0.0.1:3306--> [ MariaDB ]
   publik                 publik                      loopback only                          loopback only
```

| Prinsip | Implementasi |
|---|---|
| Isolasi layanan | MariaDB `bind-address=127.0.0.1`, port 3306 tidak dibuka di firewall; backend hanya listen di loopback |
| Least privilege | Backend berjalan sebagai user sistem `webapp` (`nologin`), `NoNewPrivileges`, `CapabilityBoundingSet=` kosong |
| Idempotensi | Semua langkah memeriksa state sebelum bertindak; service hanya di-restart bila konfigurasi benar-benar berubah |
| Zero hardcoded credentials | Secret dari `.env` (0600) → `/etc/webapp/webapp.env` (root, 0600) → `EnvironmentFile` systemd |

## Quick Start

```bash
git clone <url-repo> && cd project-root
./deploy.sh --init-env     # buat .env dengan password DB acak (atau: cp env.example .env && chmod 600 .env)
./deploy.sh --check        # opsional: validasi .env & distro, tanpa mengubah sistem
./deploy.sh                # deploy penuh; aman diulang (sudo otomatis bila perlu)
./tests/health_check.sh    # smoke test; tambahkan --self-heal untuk uji kill -9
```

Distro yang didukung: Ubuntu/Debian (apt) dan RHEL family — Rocky, AlmaLinux, Fedora (dnf), terdeteksi dari `/etc/os-release`.

## Struktur Repositori

```
project-root/
├── README.md
├── deploy.sh
├── env.example
├── app/
│   └── app.py
├── systemd/
│   └── webapp.service
├── configs/
│   ├── nginx.conf.template
│   └── database.cnf
├── scripts/
│   ├── lib.sh
│   ├── 01_setup_users.sh
│   ├── 02_install_deps.sh
│   ├── 03_configure_sec.sh
│   ├── 04_deploy_stack.sh
│   ├── 05_harden_os.sh
│   ├── 06_setup_resilience.sh
│   └── check_integrity.sh
├── tests/
│   ├── health_check.sh
│   ├── idempotency_test.sh
│   ├── m3_verify.sh
│   ├── chaos_test.sh
│   ├── audit_scan.sh
│   ├── replication_audit.sh
│   └── netns_demo.sh
└── docs/
    └── PANDUAN_AUDIT.md
```

## Fitur Robust Bash

- `set -Eeuo pipefail` + `IFS=$'\n\t'`; `-E` membuat trap `ERR` berlaku juga di dalam fungsi.
- `trap ERR` melaporkan perintah, exit code, file:baris; `trap INT TERM` keluar dengan kode 130; `trap EXIT` membersihkan direktori temporer.
- `flock` mencegah dua deploy berjalan bersamaan.
- Validasi input `.env` (nama DB/user, port, panjang password, DB_HOST harus loopback) sebelum menyentuh sistem.
- Password SQL di-escape dan dikirim via stdin (tidak tampil di `ps`).
- Config nginx divalidasi dengan `nginx -t`; bila gagal, versi lama dipulihkan otomatis.
- Modul dapat dijalankan mandiri, mis. `sudo scripts/01_setup_users.sh`.


## Hardening Systemd

`ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`, `PrivateDevices`, `NoNewPrivileges`, `RestrictSUIDSGID`, `RestrictAddressFamilies`, `SystemCallFilter=@system-service`, `ReadWritePaths` hanya `data/` dan `/var/log/webapp`, plus `Restart=always` (`RestartSec=5s`).
Audit: `systemd-analyze security webapp.service`.

## Bukti Pengujian (isi saat sprint review)

| Uji | Perintah | Hasil / Screenshot |
|---|---|---|
| Idempoten 2x | `sudo ./tests/idempotency_test.sh` | _(lampirkan `tests/evidence/`)_ |
| Smoke test | `./tests/health_check.sh --self-heal` | _(lampirkan)_ |
| Skor sandbox | `systemd-analyze security webapp.service` | _(lampirkan)_ |
| Dependensi | `systemctl list-dependencies webapp.service` | _(lampirkan)_ |
| Distro Debian-family | Ubuntu 22.04/24.04 | _(OS & tanggal)_ |
| Distro RHEL-family | Rocky/Alma 9 | _(OS & tanggal)_ |

## Milestone 3 — Network Isolation, Hardening & Peer Testing

Milestone 3 menambahkan beberapa fitur keamanan dan ketahanan sistem.

| Modul | Fungsi |
|---|---|
| `05_harden_os.sh` | Hardening OS, pengamanan SSH, dan verifikasi isolasi port layanan |
| `06_setup_resilience.sh` | File Integrity Monitoring (FIM), logrotate, journald, dan konfigurasi pemulihan layanan |
| `check_integrity.sh` | Memeriksa perubahan file berdasarkan hash SHA-256 |

### Perubahan dari Milestone 2

- `webapp.service` menggunakan `RestartSec=2s` dan batas restart untuk menangani crash berulang.
- Nginx memberikan respons JSON 503 ketika backend tidak tersedia.
- `env.example` menyediakan konfigurasi `SSH_KEY_ONLY` dan `ALERT_EMAIL`.
- FIM memeriksa integritas file konfigurasi menggunakan baseline SHA-256 dan systemd timer.

### File Integrity Monitoring (FIM)

Baseline FIM tidak otomatis diganti saat deploy ulang. Jika terdeteksi perubahan, periksa terlebih dahulu apakah perubahan tersebut sah.

Jika perubahan sudah dipastikan aman, baseline dapat dibuat ulang menggunakan:

`sudo scripts/06_setup_resilience.sh --rebaseline`

Baseline lama akan dicadangkan sebelum diganti.

### Pengujian Milestone 3

| Pengujian | Perintah |
|---|---|
| Verifikasi hardening | `sudo ./tests/m3_verify.sh` |
| Chaos testing | `sudo ./tests/chaos_test.sh --yes` |
| Network namespace | `sudo ./tests/netns_demo.sh` |
| Audit Nmap dan ApacheBench | `./tests/audit_scan.sh <IP-VM-mitra>` |
| Replikasi pada VM bersih | `sudo ./tests/replication_audit.sh` |
| Idempotensi | `sudo ./tests/idempotency_test.sh` |

**Catatan:** Pengujian yang mengubah konfigurasi sistem, jaringan, SSH, atau menghentikan layanan hanya dilakukan pada VM pengujian khusus. Audit jaringan hanya dilakukan pada VM yang sudah mendapat izin.

Panduan lengkap pengujian dan bukti peer audit tersedia di `docs/PANDUAN_AUDIT.md`.

## Troubleshooting

- Backend gagal start: `journalctl -u webapp.service -n 50`.
- Status 226/NAMESPACE: pastikan direktori `ReadWritePaths` ada (dibuat modul 01).
- RHEL/SELinux: `ausearch -m avc -ts recent`; boolean `httpd_can_network_connect` diatur modul 03.
- Ubah password DB: edit `.env`, jalankan ulang `./deploy.sh` (user DB, env runtime, dan service diperbarui).

## Alur Git (saran)

Satu branch per modul/anggota (`feat/01-users`, `feat/systemd-unit`, `feat/nginx`, ...), Pull Request ke `main`, commit kecil dan bermakna agar kontribusi tiap anggota terlihat di `git shortlog -sn`.
