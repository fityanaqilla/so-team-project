# Panduan Peer Audit Milestone 3

Pakai hanya terhadap VM tim mitra yang telah memberi izin (skema silang di slide Pertemuan 14).

## A. Sebagai Auditor (Tim Penguji)
| # | Langkah | Perintah | Lulus bila | Bukti |
|---|---|---|---|---|
| 1 | Replication audit (VM bersih) | `sudo ./tests/replication_audit.sh` | exit 0, tanpa prompt manual; catat durasi | `docs/evidence/replication_*.log` |
| 2 | Port & surface scan | `./tests/audit_scan.sh <IP> --no-ab` | hanya 22/80/443; 3306/5432/6379/8000 tertutup | `docs/evidence/audit_*/nmap.txt` + **screenshot** |
| 3 | Stress test | `./tests/audit_scan.sh <IP> --no-nmap` | Failed=0, RPS>500, <50 ms | `.../ab.txt` + **screenshot** |
| 4 | Chaos (bersama auditee, di VM mereka) | `sudo ./tests/chaos_test.sh --yes` | semua PASS; pulih <10 dtk | `docs/evidence/chaos_*.log` |
| 5 | Susun laporan | 6 bagian format slide 17 | temuan + severity + remediasi | `docs/` / PDF |

Beban 1.000 concurrent (slide 13): `AB_C=1000 ./tests/audit_scan.sh <IP> --no-nmap`.

## B. Sebagai Auditee (Tim Pengembang)
`./deploy.sh && sudo ./tests/m3_verify.sh` harus 100% lulus **sebelum** VM diserahkan. Siapkan akses SSH key untuk auditor bila chaos dijalankan di VM Anda.

## C. Klasifikasi severity (slide 17)
- **CRITICAL/HIGH**: 3306 terbuka publik; password hardcoded di repo; SELinux disabled.
- **MEDIUM**: service tidak auto-restart dalam 10 dtk; konfigurasi permission 777.
- Tambahan yang disarankan: LOW untuk temuan kosmetik/dokumentasi; INFO untuk catatan.

## D. Checklist screenshot (taruh di `docs/screenshots/`)
1. `m3_verify.sh` semua PASS · 2. `ss -tlnp` (3306 di 127.0.0.1) · 3. `nmap -p- -sV` · 4. `ab` ringkasan · 5. `chaos_test.sh` ringkasan · 6. `systemctl status m3-fim.timer` · 7. `sshd -T | grep -i passwordauth` · 8. `netns_demo.sh`.
