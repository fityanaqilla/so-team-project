#!/usr/bin/env bash
# tests/netns_demo.sh — Demo isolasi jaringan dengan Linux network namespace (slide Bagian I).
# Pakai: sudo ./tests/netns_demo.sh [setup|test|teardown|all]
# Membuktikan: namespace 'db-isolated' punya stack jaringan terpisah — loopback host (tempat MariaDB
# listen) TIDAK terjangkau dari dalamnya, dan MariaDB (bind 127.0.0.1) tidak menjawab di IP veth host.
set -u
NS=db-isolated; HOST_IP=10.200.1.1; NS_IP=10.200.1.2
[[ $EUID -eq 0 ]] || { echo "Jalankan dengan sudo." >&2; exit 1; }
tcp() { timeout 3 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }

setup() {
  ip netns add "$NS" 2>/dev/null || true
  ip link show veth-host >/dev/null 2>&1 || ip link add veth-host type veth peer name veth-db
  ip link set veth-db netns "$NS" 2>/dev/null || true
  ip addr replace "${HOST_IP}/24" dev veth-host; ip link set veth-host up
  ip netns exec "$NS" ip addr replace "${NS_IP}/24" dev veth-db
  ip netns exec "$NS" ip link set veth-db up; ip netns exec "$NS" ip link set lo up
  echo "[OK] namespace ${NS} siap (host ${HOST_IP} <-> ns ${NS_IP})"
}
test_iso() {
  local rc=0
  if ip netns exec "$NS" ping -c 2 -W 2 "$HOST_IP" >/dev/null 2>&1; then echo "[PASS] ns -> host via veth (ping ${HOST_IP})"; else echo "[FAIL] ping veth gagal"; rc=1; fi
  if ip netns exec "$NS" bash -c "timeout 3 bash -c 'exec 3<>/dev/tcp/127.0.0.1/3306'" 2>/dev/null; then echo "[FAIL] ns dapat menjangkau 127.0.0.1:3306 (seharusnya loopback ns terpisah)"; rc=1; else echo "[PASS] 127.0.0.1:3306 di dalam ns TIDAK terjangkau (loopback terisolasi)"; fi
  if ip netns exec "$NS" bash -c "timeout 3 bash -c 'exec 3<>/dev/tcp/${HOST_IP}/3306'" 2>/dev/null; then echo "[FAIL] MariaDB menjawab di ${HOST_IP}:3306 (bind-address terlalu longgar)"; rc=1; else echo "[PASS] MariaDB tidak menjawab di ${HOST_IP}:3306 (bind 127.0.0.1 bekerja)"; fi
  return $rc
}
teardown() { ip netns del "$NS" 2>/dev/null || true; ip link del veth-host 2>/dev/null || true; echo "[OK] namespace dibersihkan"; }

case ${1:-all} in
  setup) setup ;; test) test_iso ;; teardown) teardown ;;
  all) setup; test_iso; rc=$?; teardown; exit $rc ;;
  *) echo "Pakai: $0 [setup|test|teardown|all]" >&2; exit 2 ;;
esac
