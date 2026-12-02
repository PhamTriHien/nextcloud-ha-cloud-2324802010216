#!/usr/bin/env bash
set -euo pipefail

NC1_FIP="${1:?Usage: verify-phase1-openstack.sh <nc1_fip> <nc2_fip>}"
NC2_FIP="${2:?Missing nc2_fip}"
KEY="${HOME}/.ssh/os_ops_ed25519"
SSH_OPTS="-i $KEY -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"

echo "=== OPENSTACK RESOURCES ==="
sudo -u stack -H bash -lc '
  set +u
  source /opt/stack/devstack/openrc admin admin
  set -u
  openstack service list -f value -c Name -c Type
  openstack hypervisor list
  openstack network list
  openstack security group list
  openstack server list -c Name -c Status -c Networks -c Image
'

echo "=== VERIFY 3 KVM INSTANCES OVER SSH ==="
CHECK_CMD='cloud-init status --wait >/dev/null 2>&1 || true; hostname; ip -4 -br addr; ip route show default; df -h /; python3 -c "import urllib.request; req=urllib.request.Request(\"https://1.1.1.1\", headers={\"User-Agent\":\"curl/8.0\"}); print(\"INTERNET_HTTP=\", urllib.request.urlopen(req, timeout=8).status)"'
ssh $SSH_OPTS "phamtrihien@${NC1_FIP}" "$CHECK_CMD"
ssh $SSH_OPTS "phamtrihien@${NC2_FIP}" "$CHECK_CMD"
ssh $SSH_OPTS -o "ProxyCommand=ssh $SSH_OPTS -W %h:%p phamtrihien@${NC1_FIP}" "phamtrihien@10.10.20.10" "$CHECK_CMD"

echo "=== CONTROLLER RESOURCES ==="
free -h
df -h /
echo "PHASE1_OPENSTACK_VERIFIED=OK"
