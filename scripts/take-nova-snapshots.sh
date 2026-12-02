#!/usr/bin/env bash
set -euo pipefail
TAG="${1:?Usage: take-nova-snapshots.sh <snapshot-tag>}"

sudo -u stack -H bash -lc "
  set -euo pipefail
  set +u
  source /opt/stack/devstack/openrc admin admin
  set -u
  for vm in vps-nc1-2324802010216 vps-nc2-2324802010216 vps-db-2324802010216; do
    snap=\"\${vm}-${TAG}\"
    if ! openstack image show \"\$snap\" >/dev/null 2>&1; then
      openstack server image create --name \"\$snap\" --wait \"\$vm\" >/dev/null
    fi
    echo \"NOVA_SNAPSHOT_OK=\$snap\"
  done
  openstack image list -c Name -c Status
"
