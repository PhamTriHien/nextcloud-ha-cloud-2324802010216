#!/usr/bin/env bash
set -euo pipefail

# 1. Install Terraform Linux amd64 binary
if ! command -v terraform >/dev/null 2>&1; then
  TF_VER="$(curl -fsSL https://checkpoint-api.hashicorp.com/v1/check/terraform | jq -r '.current_version')"
  curl -fsSL -o /tmp/terraform.zip "https://releases.hashicorp.com/terraform/${TF_VER}/terraform_${TF_VER}_linux_amd64.zip"
  unzip -oq /tmp/terraform.zip -d /tmp/tf_bin
  sudo install -m 0755 /tmp/tf_bin/terraform /usr/local/bin/terraform
  rm -rf /tmp/terraform.zip /tmp/tf_bin
fi
terraform version

# 2. Generate in-controller SSH keypair for Ansible provisioning
mkdir -p ~/.ssh
chmod 700 ~/.ssh
if [ ! -f ~/.ssh/os_ops_ed25519 ]; then
  ssh-keygen -t ed25519 -N "" -C "ansible-ops@openstack-2324802010216" -f ~/.ssh/os_ops_ed25519
fi

# 3. Upload Ubuntu 24.04 Minimal Cloud Image into OpenStack Glance
sudo -u stack -H bash -lc '
  set -euo pipefail
  set +u
  source /opt/stack/devstack/openrc admin admin
  set -u
  if ! openstack image show ubuntu-24.04-cloud >/dev/null 2>&1; then
    IMG="/tmp/ubuntu-24.04-minimal-cloudimg-amd64.img"
    curl -fSL -o "$IMG" "https://cloud-images.ubuntu.com/minimal/releases/noble/release/ubuntu-24.04-minimal-cloudimg-amd64.img"
    openstack image create "ubuntu-24.04-cloud" \
      --file "$IMG" \
      --disk-format qcow2 \
      --container-format bare \
      --public
    rm -f "$IMG"
  fi
  openstack image list
'
echo "CONTROLLER_PUBKEY=$(cat ~/.ssh/os_ops_ed25519.pub)"
