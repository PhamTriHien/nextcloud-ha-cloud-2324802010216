#!/usr/bin/env bash
set -euo pipefail

PRIMARY_IF="$(ip -o -4 route show to default | awk '{print $5; exit}')"
if [ -z "$PRIMARY_IF" ]; then
  echo "ERROR: Could not detect primary default route interface"
  exit 1
fi

sudo tee /usr/local/sbin/devstack-net-restore.sh >/dev/null <<EOF
#!/usr/bin/env bash
set -euo pipefail
ip link set br-ex up || true
ip link set dev br-ex mtu 1400 || true
if ! ip -4 addr show dev br-ex | grep -q '172\.24\.4\.1/24'; then
  ip addr add 172.24.4.1/24 dev br-ex || true
fi
sysctl -w net.ipv4.ip_forward=1 >/dev/null
ethtool -K ${PRIMARY_IF} tx off tso off gso off gro off >/dev/null 2>&1 || true
ethtool -K br-ex tx off tso off gso off gro off >/dev/null 2>&1 || true
if ! iptables -t nat -C POSTROUTING -s 172.24.4.0/24 -o ${PRIMARY_IF} -j MASQUERADE 2>/dev/null; then
  iptables -t nat -A POSTROUTING -s 172.24.4.0/24 -o ${PRIMARY_IF} -j MASQUERADE
fi
if ! iptables -t mangle -C POSTROUTING -o ${PRIMARY_IF} -p tcp -j CHECKSUM --checksum-fill 2>/dev/null; then
  iptables -t mangle -A POSTROUTING -o ${PRIMARY_IF} -p tcp -j CHECKSUM --checksum-fill || true
fi
if ! iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360 2>/dev/null; then
  iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360
fi
if ! iptables -C FORWARD -s 172.24.4.0/24 -j ACCEPT 2>/dev/null; then
  iptables -I FORWARD 1 -s 172.24.4.0/24 -j ACCEPT
fi
if ! iptables -C FORWARD -d 172.24.4.0/24 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null; then
  iptables -I FORWARD 1 -d 172.24.4.0/24 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
fi
EOF
sudo chmod 0755 /usr/local/sbin/devstack-net-restore.sh

sudo tee /etc/systemd/system/devstack-net-restore.service >/dev/null <<'EOF'
[Unit]
Description=Restore OpenStack br-ex 172.24.4.1/24 and SNAT MASQUERADE on boot
After=network-online.target ovn-controller.service devstack@q-svc.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/devstack-net-restore.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable devstack-net-restore.service
sudo systemctl restart devstack-net-restore.service
ip -4 -br addr show br-ex
sudo iptables -t nat -S POSTROUTING | grep 172.24.4.0/24
sudo iptables -t mangle -S FORWARD | grep TCPMSS
