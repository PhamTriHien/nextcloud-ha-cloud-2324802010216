#!/usr/bin/env bash
set -euo pipefail

# 1. Create 4 GB swapfile + tune swappiness + enable KSM for dense KVM VM packing
if [ ! -f /swapfile ]; then
  sudo fallocate -l 4G /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile
  sudo swapon /swapfile
  if ! grep -q '^/swapfile ' /etc/fstab; then
    echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  fi
fi

cat <<'EOF' | sudo tee /etc/sysctl.d/99-openstack-host.conf >/dev/null
vm.swappiness = 10
net.ipv4.ip_forward = 1
EOF
sudo sysctl --system >/dev/null

cat <<'EOF' | sudo tee /etc/systemd/system/enable-ksm.service >/dev/null
[Unit]
Description=Enable Linux Kernel Samepage Merging (KSM) for OpenStack KVM
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo 1 > /sys/kernel/mm/ksm/run'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now enable-ksm.service

# 2. Install base KVM / DevStack / Ansible / Security-audit tools
while sudo fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 || sudo fuser /var/lib/apt/lists/lock >/dev/null 2>&1; do
  sleep 2
done
sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
  git curl wget jq unzip python3-venv python3-yaml cpu-checker qemu-kvm libvirt-daemon-system ansible rsync nmap

kvm-ok

# 3. Create DevStack service user 'stack' and clone OpenStack stable/2025.2 (supported on Ubuntu 24.04 Noble)
if ! id stack >/dev/null 2>&1; then
  sudo useradd -s /bin/bash -d /opt/stack -m stack
fi
sudo chmod 755 /opt/stack
echo 'stack ALL=(ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/stack >/dev/null
sudo chmod 0440 /etc/sudoers.d/stack

if [ ! -d /opt/stack/devstack/.git ]; then
  sudo -u stack git clone -b stable/2025.2 https://opendev.org/openstack/devstack /opt/stack/devstack
fi

echo "DEVSTACK_PREP_OK"
