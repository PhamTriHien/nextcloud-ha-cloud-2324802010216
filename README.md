# Nextcloud HA Cloud Storage trên OpenStack DevStack (MSSV 2324802010216)

Kho lưu trữ hạ tầng dưới dạng mã (Infrastructure as Code — Terraform & Ansible) và kịch bản vận hành tự động cho hệ thống lưu trữ đám mây cá nhân **Nextcloud 35.0.3 High Availability (Active-Active)** kết hợp giám sát **Uptime Kuma 1.23.16** và cảnh báo **Telegram** trên nền tảng **OpenStack DevStack (`stable/2025.2`) KVM** chạy trong **VMware Workstation Pro 17.5.2**.

---

## 1. Tổng quan dự án (Project Overview)

| Hạng mục | Thông số thực tế |
| --- | --- |
| Sinh viên thực hiện | Phạm Trí Hiển — MSSV `2324802010216` |
| Nền tảng ảo hóa & Cloud IaaS | VMware Workstation Pro `17.5.2` (AMD-V Nested Virtualization) -> OpenStack DevStack `stable/2025.2` (`LIBVIRT_TYPE=kvm`, `/dev/kvm`) |
| Dịch vụ cốt lõi (SaaS) | Nextcloud `35.0.3` (Nginx Split-Horizon + PHP 8.3-FPM + APCu + PostgreSQL 16 + Redis 7 + NFSv4.2) |
| Giám sát & Cảnh báo | Uptime Kuma `1.23.16` (6 monitor: Public HTTPS, 2 App Nodes, PostgreSQL, Redis, NFSv4) + Telegram Bot `@cloud2324802010216_bot` |
| Cổng truy cập người dùng (Public Edge) | `https://drive.phamtrihien.cloud` (Nextcloud) · `https://status.phamtrihien.cloud` (Public Status Page) |
| Cổng quản trị (Admin VPN-only) | Tailscale WireGuard Mesh (`100.64.0.0/10`) -> SSH `:22`, Nextcloud Admin HTTPS `:8443`, Uptime Kuma Admin HTTPS `:8444` |
| Cơ chế bảo mật mật khẩu / khóa | Không lưu bất kỳ mật khẩu, token hay private key nào trong Git; toàn bộ bí mật cục bộ được nạp từ `.env` (tham chiếu `.env.example`) thông qua `scripts/init-local-secrets.py` |

Hệ thống áp dụng kiến trúc **2 cổng vào tách biệt (Split-Horizon)** và **phòng thủ chiều sâu 2 lớp tường lửa**:
- **Người dùng cuối (End Users)** chỉ đi qua Cloudflare Edge (TLS 1.3) vào **Active-Active Cloudflare Tunnel HA** (`nextcloud-ha-2324802010216`) chạy đồng thời trên cả hai node ứng dụng (`vps-nc1` và `vps-nc2`), hoàn toàn không mở cổng public ingress trực tiếp trên hạ tầng OpenStack. Mọi đường dẫn quản trị (`/settings/admin`, `/settings/users`, `/ocs/v[12].php/cloud/users`, `/core/ajax/update.php`, `/dashboard`, `/settings`, `/manage-status-page`, `/setup`, `/maintenance`, `/api/entry`) bị chặn cứng bằng `HTTP 403` trên cổng public `:8080` và `:8082`.
- **Quản trị viên (Admin)** kết nối qua mạng riêng ảo **Tailscale WireGuard** (`100.64.0.0/10`) để truy cập SSH `:22` (chỉ xác thực khóa Ed25519, cấm `root` và mật khẩu), trang quản trị Nextcloud `:8443` (bắt buộc 2FA TOTP cho nhóm `admin`), và giao diện quản trị Uptime Kuma `:8444`.

---

## 2. Kiến trúc hạ tầng & phân vùng mạng (Infrastructure & Network Zones)

### 2.1. Máy chủ OpenStack Host & Mạng ngoài

| Thành phần | Tài nguyên / Cấu hình | Địa chỉ IP / CIDR | Ghi chú |
| --- | --- | --- | --- |
| Máy ảo OpenStack Host (`openstack-2324802010216`) | 6 vCPU, 10240 MB RAM, 60 GB disk + 4 GB swapfile + Linux KSM | `eth-host`: `192.168.40.50/24` (GW VMnet8 `192.168.40.2`, MAC `00:50:56:20:00:50`) · Tailscale: `100.125.129.85` | Ubuntu 24.04 LTS, DevStack Core IaaS (Keystone, Glance, Placement, Nova, Neutron OVN, Horizon) |
| External Bridge (`br-ex`) | MTU `1400`, TCPMSS `1360`, SNAT MASQUERADE qua `eth-host` | `172.24.4.1/24` (Floating Pool `172.24.4.100–172.24.4.200`) | Tự phục hồi sau reboot qua `devstack-net-restore.service` |
| Virtual Router (`router-cloud-2324802010216`) | Định tuyến liên vùng & SNAT ra Internet | External SNAT: `172.24.4.176` · Service GW: `192.168.100.1` · Data GW: `10.10.20.1` | Kết nối mạng `public`, `net-service-2324802010216`, `net-data-2324802010216` |

### 2.2. Hai phân vùng mạng ảo (Neutron Networks)

- **Zone 1 — Service Network (`net-service-2324802010216` / `sub-service-2324802010216`)**:
  - CIDR: `192.168.100.0/24`, Gateway: `192.168.100.1`, DHCP Pool: `192.168.100.100–192.168.100.200`, DNS: `1.1.1.1, 8.8.8.8`.
  - Chứa 2 node ứng dụng Nextcloud HA + Uptime Kuma + Cloudflare Tunnel HA; mỗi node gắn Floating IP để đi ra ngoài qua `br-ex`.
- **Zone 2 — Isolated Data Network (`net-data-2324802010216` / `sub-data-2324802010216`)**:
  - CIDR: `10.10.20.0/24`, Gateway: `10.10.20.1`, DHCP Pool: `10.10.20.100–10.10.20.200`, DNS: `1.1.1.1, 8.8.8.8`.
  - Cô lập hoàn toàn lưu lượng nội bộ PostgreSQL (`5432`), Redis (`6379`), NFSv4 (`2049`), healthcheck nội bộ và sao lưu offsite. Node dữ liệu `vps-db` **không bao giờ được cấp Floating IP**.

### 2.3. Chi tiết 3 máy chủ KVM VPS & Tailscale VPN Mesh

| Hostname KVM VPS | Flavor & Tài nguyên | NIC Zone 1 (`ens3`) & Floating IP | NIC Zone 2 (`ens4`/`ens3`) | Tailscale IP (`tailscale0`) | Security Group | Dịch vụ đảm nhiệm |
| --- | --- | --- | --- | --- | --- | --- |
| `vps-nc1-2324802010216` | `m1.cloud.app` (2 vCPU, 1536 MB RAM, 15 GB disk) | `192.168.100.21` / FIP `172.24.4.165` | `10.10.20.21` (`use-routes: false`) | `100.103.195.110` | `sg-service-2324802010216` | Nextcloud 35.0.3 (Active #1, cron `*/5`), Nginx Split-Horizon (`:8080`, `:8082` proxy, `:8443`), PHP 8.3-FPM, `cloudflared-ha`, Fail2ban, UFW |
| `vps-nc2-2324802010216` | `m1.cloud.app` (2 vCPU, 1536 MB RAM, 15 GB disk) | `192.168.100.22` / FIP `172.24.4.135` | `10.10.20.22` (`use-routes: false`) | `100.73.95.110` | `sg-service-2324802010216` | Nextcloud 35.0.3 (Active #2), Uptime Kuma 1.23.16 (`127.0.0.1:3001`), Nginx Split-Horizon (`:8080`, `:8082`, `:8443`, `:8444`), Offsite Backup Receiver (`ncbackup`), `cloudflared-ha`, Fail2ban, UFW |
| `vps-db-2324802010216` | `m1.cloud.data` (2 vCPU, 1280 MB RAM, 15 GB disk) | *Không gắn Zone 1 & Không có Floating IP* | `10.10.20.10` (`ens3`) | `100.69.79.104` | `sg-data-2324802010216` | PostgreSQL 16 (`:5432`), Redis 7 (`:6379`, `256mb` LRU), NFSv4-only (`TCP :2049`, `/srv/nextcloud/data`), Daily Backup Timer (`02:30`), Fail2ban, UFW |

**Tailscale VPN Mesh (`100.64.0.0/10`)**: bao gồm Admin Laptop `desktop-ugpvfn8` (`100.114.123.123`), OpenStack Host `openstack-2324802010216` (`100.125.129.85`), và 3 KVM VPS nêu trên.

**Cloudflare Tunnel Active-Active HA (`nextcloud-ha-2324802010216`)**: dịch vụ `cloudflared-ha.service` chạy song song trên cả `vps-nc1` và `vps-nc2` bằng cùng một tunnel token qua giao thức `--protocol http2`, tự động cân bằng tải và chuyển mạch dự phòng cho `drive.phamtrihien.cloud` (`http://127.0.0.1:8080`) và `status.phamtrihien.cloud` (`http://127.0.0.1:8082`).

---

## 3. Ma trận tường lửa 2 lớp & Split-Horizon (Two-Layer Firewall Matrix)

Sau khi hoàn tất Phase 3 (`enable_bootstrap_access = false`), hệ thống duy trì chính sách **Default Deny Incoming** ở cả 2 lớp độc lập:

### 3.1. Lớp 1 — OpenStack Security Groups (Neutron OVN)

| Security Group | Chiều | Giao thức / Cổng | Nguồn được phép | Mục đích |
| --- | --- | --- | --- | --- |
| `sg-service-2324802010216` | Egress | All IPv4 | `0.0.0.0/0` | Kết nối outbound Cloudflare Tunnel, Tailscale, APT, Telegram |
| `sg-service-2324802010216` | Ingress | `UDP 41641` | `0.0.0.0/0` | Truyền tải đường hầm WireGuard của Tailscale |
| `sg-service-2324802010216` | Ingress | `TCP 22, 8443, 8444` | `100.64.0.0/10` | SSH, Nextcloud Admin và Uptime Kuma Admin chỉ qua Tailscale VPN |
| `sg-service-2324802010216` | Ingress | `TCP 8080` | `10.10.20.22/32` | Uptime Kuma (`vps-nc2`) kiểm tra sức khỏe `vps-nc1` |
| `sg-service-2324802010216` | Ingress | `TCP 8082` | `10.10.20.21/32` | Proxy trang trạng thái từ `vps-nc1` sang `vps-nc2` |
| `sg-service-2324802010216` | Ingress | `TCP 22` | `10.10.20.10/32` | Đẩy gói sao lưu offsite qua SCP/SSH từ `vps-db` sang `vps-nc2` |
| `sg-service-2324802010216` | Ingress | `ICMP` | `192.168.100.0/24`, `10.10.20.0/24`, `172.24.4.1/32`, `100.64.0.0/10` | Chẩn đoán mạng nội bộ và VPN |
| `sg-data-2324802010216` | Egress | All IPv4 | `0.0.0.0/0` | Đồng bộ Tailscale, đẩy backup nội bộ và cập nhật bảo mật APT |
| `sg-data-2324802010216` | Ingress | `TCP 5432, 6379, 2049` | Remote SG `sg-service-2324802010216` | Chỉ cho phép các node thuộc nhóm Service truy cập PostgreSQL, Redis, NFSv4 |
| `sg-data-2324802010216` | Ingress | `UDP 41641` | `0.0.0.0/0` | Truyền tải WireGuard Tailscale |
| `sg-data-2324802010216` | Ingress | `TCP 22` | `100.64.0.0/10` | Quản trị SSH chỉ qua Tailscale VPN |
| `sg-data-2324802010216` | Ingress | `ICMP` | `10.10.20.0/24`, `100.64.0.0/10` | Chẩn đoán mạng Zone 2 và VPN |

### 3.2. Lớp 2 — UFW trên từng VPS & Nginx Split-Horizon

Mặc định trên cả 3 VPS: `ufw default deny incoming`, `ufw default allow outgoing`, `ufw logging on`.

| Node | Quy tắc UFW Ingress được phép | Cấu hình Nginx Split-Horizon |
| --- | --- | --- |
| `vps-nc1-2324802010216` | `41641/udp` (Anywhere) · `22/tcp`, `8443/tcp` trên `tailscale0` từ `100.64.0.0/10` · `8080/tcp` từ `10.10.20.22` | `:8080` phục vụ `drive.phamtrihien.cloud` qua `cloudflared` (chặn 403 đường dẫn admin) · `:8082` proxy sang `10.10.20.22:8082` (chặn 403 đường dẫn quản trị Kuma) · `:8443` HTTPS `allow 100.64.0.0/10; deny all;` |
| `vps-nc2-2324802010216` | `41641/udp` (Anywhere) · `22/tcp`, `8443/tcp`, `8444/tcp` trên `tailscale0` từ `100.64.0.0/10` · `8082/tcp` từ `10.10.20.21` · `22/tcp` từ `10.10.20.10` | `:8080` phục vụ `drive.phamtrihien.cloud` (chặn 403 admin) · `:8082` proxy sang `127.0.0.1:3001` (chặn 403 admin Kuma) · `:8443` (Nextcloud Admin) & `:8444` (Uptime Kuma Admin) HTTPS `allow 100.64.0.0/10; deny all;` |
| `vps-db-2324802010216` | `41641/udp` (Anywhere) · `22/tcp` trên `tailscale0` từ `100.64.0.0/10` · `5432/tcp`, `6379/tcp`, `2049/tcp` chỉ từ `10.10.20.21` và `10.10.20.22` | Không chạy Nginx/HTTP; PostgreSQL và Redis chỉ bind trên `10.10.20.10` và `127.0.0.1`; NFSv4 export giới hạn tuyệt đối 2 IP app node |

---

## 4. Cấu trúc mã nguồn thư mục dự án (Repository Structure)

Cây thư mục dưới đây phản ánh chính xác các tệp mã nguồn theo dõi trong kho (không chứa tệp bí mật cục bộ đã bị loại trừ bởi `.gitignore` gồm `.env`, `openstack/local.conf`, `terraform/terraform.tfvars`, `ansible/group_vars/secrets.yml`, `*.tfstate*`, khóa SSH/TLS):

```text
nextcloud-ha-cloud-2324802010216/
├── .env.example
├── .gitignore
├── README.md
├── openstack/
│   └── local.conf.example
├── terraform/
│   ├── main.tf
│   ├── outputs.tf
│   ├── providers.tf
│   ├── terraform.tfvars.example
│   └── variables.tf
├── ansible/
│   ├── ansible.cfg
│   ├── inventory.ini
│   ├── group_vars/
│   │   └── all.yml
│   ├── playbooks/
│   │   ├── site.yml
│   │   └── phase3_edge_lockdown.yml
│   └── roles/
│       ├── common/
│       │   ├── handlers/main.yml
│       │   ├── tasks/main.yml
│       │   └── templates/01-hardening.conf.j2
│       ├── db_node/
│       │   ├── handlers/main.yml
│       │   ├── tasks/main.yml
│       │   └── templates/pg_hba.conf.j2
│       ├── nextcloud_node/
│       │   ├── files/fail2ban-nextcloud.conf
│       │   ├── handlers/main.yml
│       │   ├── tasks/main.yml
│       │   └── templates/
│       │       ├── nginx-nextcloud.conf.j2
│       │       └── php-nextcloud.ini.j2
│       ├── monitoring/
│       │   ├── handlers/main.yml
│       │   ├── tasks/main.yml
│       │   └── templates/nginx-status.conf.j2
│       ├── backup/
│       │   ├── tasks/main.yml
│       │   └── templates/
│       │       ├── backup-nextcloud.sh.j2
│       │       └── restore-nextcloud.sh.j2
│       ├── tailscale_vpn/
│       │   └── tasks/main.yml
│       ├── cloudflare_ha/
│       │   ├── handlers/main.yml
│       │   └── tasks/main.yml
│       └── ufw_lockdown/
│           ├── handlers/main.yml
│           └── tasks/main.yml
└── scripts/
    ├── configure-devstack-nat.sh
    ├── configure-uptime-kuma.mjs
    ├── generate-local-conf.py
    ├── init-local-secrets.py
    ├── install-terraform-glance.sh
    ├── prepare-devstack.sh
    ├── provision-vmware-openstack.ps1
    ├── render-tfvars.py
    ├── take-nova-snapshots.sh
    └── verify-phase1-openstack.sh
```

---

## 5. Hướng dẫn dựng lại hệ thống từ đầu (Reproducible Step-by-Step Deployment)

### Bước 0: Khởi tạo tệp bí mật cục bộ (Local Secrets — không commit Git)

Sao chép mẫu biến môi trường và sinh mật khẩu mạnh ngẫu nhiên cục bộ trên máy trạm Windows:

```powershell
Copy-Item .env.example .env
# Điền các giá trị tích hợp Phase 3 (TAILSCALE_AUTHKEY, CLOUDFLARE_TUNNEL_TOKEN,
# TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID) vào .env khi sẵn sàng cho Phase 3.
python scripts/init-local-secrets.py
```

Kịch bản `scripts/init-local-secrets.py` tự động sinh đầy đủ mật khẩu nội bộ (`VM_SUDO_PW`, SHA-512 hash `VM_SUDO_PW_HASH`, `OS_*_PASSWORD`, `NC_DB_PASSWORD`, `NC_REDIS_PASSWORD`, `NC_ADMIN_PASSWORD`, `NC_ADMIN_TOTP_SECRET`, `NC_DEMO_USER_PASSWORD`) và ghi ra `.env` cùng `ansible/group_vars/secrets.yml`.

### Bước 1: Tạo máy ảo OpenStack Host trên VMware Workstation Pro

Yêu cầu: có sẵn image gốc Ubuntu 24.04 (`C:\HyperV\Base\ubuntu-24.04-base.vhdx`), `qemu-img.exe`, khóa SSH tại `~/.ssh/id_ed25519.pub` và mạng NAT VMnet8 dải `192.168.40.0/24` (GW `192.168.40.2`).

```powershell
powershell -ExecutionPolicy Bypass -File scripts/provision-vmware-openstack.ps1
# Khởi động VM từ VMware Workstation Pro hoặc vmrun:
# vmrun -T ws start "C:\VMs\openstack-2324802010216\openstack-2324802010216.vmx" nogui
```

### Bước 2: Cài đặt OpenStack DevStack `stable/2025.2`, NAT `br-ex` và Glance Image

Sinh tệp `openstack/local.conf` cục bộ từ `.env` và đẩy lên máy chủ OpenStack `192.168.40.50`:

```powershell
python scripts/generate-local-conf.py
scp scripts/prepare-devstack.sh scripts/configure-devstack-nat.sh scripts/install-terraform-glance.sh openstack/local.conf phamtrihien@192.168.40.50:/tmp/
```

Thực thi trên máy chủ `openstack-2324802010216`:

```bash
bash /tmp/prepare-devstack.sh
sudo cp /tmp/local.conf /opt/stack/devstack/local.conf
sudo chown stack:stack /opt/stack/devstack/local.conf
sudo -u stack -H bash -lc "cd /opt/stack/devstack && ./stack.sh"

# Thiết lập br-ex (172.24.4.1/24, MTU 1400, TCPMSS 1360, SNAT) bền vững sau reboot
bash /tmp/configure-devstack-nat.sh

# Cài Terraform, tạo khóa SSH controller (~/.ssh/os_ops_ed25519) và nạp Ubuntu 24.04 vào Glance
bash /tmp/install-terraform-glance.sh
```

### Bước 3: Khởi tạo 2 vùng mạng, Security Groups và 3 KVM VPS bằng Terraform

Ghi nhận chuỗi `CONTROLLER_PUBKEY` từ bước trên, sinh `terraform/terraform.tfvars` trên máy trạm và đồng bộ mã nguồn lên controller:

```powershell
python scripts/render-tfvars.py "<CONTROLLER_PUBKEY>"
scp -r terraform ansible scripts phamtrihien@192.168.40.50:~/cloud-project/
```

Chạy Terraform trên `openstack-2324802010216`:

```bash
cd ~/cloud-project/terraform
terraform init
terraform plan
terraform apply -auto-approve
terraform output

# Xác minh 3 KVM VPS hoạt động & có kết nối Internet outbound
bash ~/cloud-project/scripts/verify-phase1-openstack.sh <NC1_FIP> <NC2_FIP>
```

Cập nhật địa chỉ Floating IP trong `ansible/inventory.ini` nếu OpenStack cấp phát IP mới ngoài `172.24.4.165` / `172.24.4.135`.

### Bước 4: Triển khai Data Zone, Nextcloud HA, Uptime Kuma & Offsite Backup bằng Ansible

```bash
cd ~/cloud-project/ansible
ansible-playbook playbooks/site.yml
```

Playbook `site.yml` lần lượt triển khai:
1. `common`: múi giờ `Asia/Ho_Chi_Minh`, `unattended-upgrades`, SSH key-only hardening, Fail2ban `sshd`, Chrony.
2. `db_node`: PostgreSQL 16 (`10.10.20.10:5432`), Redis 7 (`10.10.20.10:6379`), NFSv4-only (`TCP 2049`, `/srv/nextcloud/data`).
3. `nextcloud_node`: mount NFSv4.2 `/mnt/nextcloud/data`, PHP 8.3-FPM + APCu + Redis session/locking, cài Nextcloud trên `vps-nc1` và đồng bộ nguyên bản `config.php` sang `vps-nc2`, Nginx Split-Horizon (`:8080`, `:8443`), Fail2ban `nextcloud`, tạo 12 tài khoản người dùng kèm hạn mức quota và bắt buộc 2FA TOTP cho nhóm `admin`.
4. `monitoring`: Node.js 20 LTS, Uptime Kuma `1.23.16` lắng nghe nội bộ `127.0.0.1:3001` trên `vps-nc2`, Nginx Split-Horizon (`:8082`, `:8444`).
5. `backup`: khóa SSH sao lưu riêng, `backup-nextcloud.sh`, `restore-nextcloud.sh`, và `nextcloud-backup.timer` chạy lúc `02:30` hàng ngày.

Tạo snapshot an toàn sau Phase 2 (khuyến nghị):

```bash
bash ~/cloud-project/scripts/take-nova-snapshots.sh phase2-clean
```

### Bước 5: Phase 3 — Tailscale VPN Mesh, Cloudflare Tunnel HA, Uptime Kuma & Khóa tường lửa 2 lớp

1. Đảm bảo đã bổ sung `TAILSCALE_AUTHKEY`, `CLOUDFLARE_TUNNEL_TOKEN`, `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` vào `.env`, chạy lại `python scripts/init-local-secrets.py` và đồng bộ `ansible/group_vars/secrets.yml` lên controller.
2. Chạy playbook Phase 3 để gia nhập Tailscale mesh trên cả 3 VPS, bật `cloudflared-ha` Active-Active trên cả `vps-nc1` và `vps-nc2`, và kích hoạt khóa tường lửa Lớp 2 (UFW + Nginx VPN-only):

```bash
cd ~/cloud-project/ansible
ansible-playbook playbooks/phase3_edge_lockdown.yml
```

3. Cấu hình tự động 6 monitor, Telegram Alert và trang trạng thái công khai `/status/cloud-2324802010216` trên `vps-nc2-2324802010216` (chạy trực tiếp trên `vps-nc2` qua Tailscale SSH):

```bash
KUMA_USER="admin2324802010216" \
KUMA_PASS="<KUMA_ADMIN_PASSWORD>" \
TELEGRAM_BOT_TOKEN="<TELEGRAM_BOT_TOKEN>" \
TELEGRAM_CHAT_ID="<TELEGRAM_CHAT_ID>" \
node /path/to/scripts/configure-uptime-kuma.mjs
```

4. Khóa chặt Lớp 1 (OpenStack Security Groups) — thu hồi toàn bộ quy tắc bootstrap tạm thời sau khi đã xác minh truy cập SSH qua Tailscale VPN:

```bash
cd ~/cloud-project/terraform
terraform apply -var="enable_bootstrap_access=false" -auto-approve
```

### Bước 6: Kiểm chứng sao lưu offsite & diễn tập khôi phục không gián đoạn

Thực thi trên `vps-db-2324802010216` (qua Tailscale SSH `phamtrihien@100.69.79.104`):

```bash
sudo /usr/local/sbin/backup-nextcloud.sh
sudo /usr/local/sbin/restore-nextcloud.sh --verify latest
```

Kết quả đạt chuẩn khi lệnh in `BACKUP_OK ...` và `RESTORE_VERIFY_OK ...` xác nhận checksum `SHA-256` trùng khớp, giải nén đầy đủ dữ liệu người dùng và khôi phục thành công `pg_dump` vào cơ sở dữ liệu kiểm thử tạm `nextcloud_restore_verify`.

---

## 6. Cam kết SLA / SLO & Quy trình sao lưu / khôi phục

### 6.1. Chỉ tiêu SLA / SLO cam kết & Kết quả thực nghiệm diễn tập

| Chỉ số | Mục tiêu cam kết (SLO) | Kết quả đo thực tế (02/12/2026) |
| --- | --- | --- |
| Tính sẵn sàng (Availability) | `>= 99.5% / tháng` (tối đa ~3.6 giờ downtime/tháng) | Diễn tập tắt cưỡng bức `vps-nc1` (Active-Active HA): **52/55** yêu cầu công khai đạt `HTTP 200` (**94.55%** trong cửa sổ tắt nóng 62s), tự chuyển mạch sang `vps-nc2` sau ~21s; tải tệp WebDAV trong lúc `vps-nc1` tắt trả về `HTTP 200` khớp `SHA-256` |
| Độ trễ phản hồi HTTPS | `< 500 ms` (mục tiêu tải bình thường) | Trung bình `501.1 ms` qua Cloudflare Edge (tối đa `724.9 ms` lúc chuyển mạch tải) |
| Mục tiêu điểm khôi phục (RPO) | `<= 24 giờ` | Sao lưu nóng hằng ngày lúc `02:30` (`nextcloud-backup.timer`), lưu trữ offsite 7 phiên gần nhất trên `vps-nc2` |
| Mục tiêu thời gian khôi phục (RTO) | `<= 15 phút` | Diễn tập tắt cưỡng bức `vps-db`: phục hồi hoàn toàn dịch vụ công khai trong **31 giây** (`07:46:50` -> `07:47:21 UTC`), toàn vẹn dữ liệu WebDAV `SHA-256` giữ nguyên |

### 6.2. Quy trình sao lưu (`backup-nextcloud.sh`) và khôi phục (`restore-nextcloud.sh`)

- **Sao lưu tự động (`backup-nextcloud.sh`)**:
  1. Khóa chống chạy chồng lấn bằng `flock` (`/var/lock/nextcloud-backup.lock`).
  2. Dump nóng cơ sở dữ liệu PostgreSQL ở định dạng nén nhị phân (`pg_dump -Fc nextcloud_db > nextcloud_db.dump`).
  3. Đóng gói thư mục dữ liệu dùng chung `/srv/nextcloud/data` (`nextcloud_data.tar.gz`) kèm bản sao cấu hình `config.php`.
  4. Tạo bảng kiểm băm `SHA256SUMS` cho toàn bộ tệp trong gói sao lưu.
  5. Truyền tải qua vùng mạng cô lập Zone 2 (`10.10.20.10` -> `10.10.20.22`) bằng khóa SSH chuyên biệt `/root/.ssh/id_backup_ed25519` (được giới hạn `no-port-forwarding,no-X11-forwarding,no-agent-forwarding` trên tài khoản `ncbackup`) vào `/var/backups/nextcloud-offsite/<TIMESTAMP>/`.
  6. Tự động giữ lại **7 bản sao lưu gần nhất** và dọn sạch thư mục tạm cục bộ.
- **Kiểm tra & Khôi phục (`restore-nextcloud.sh`)**:
  - Chế độ kiểm định an toàn (`--verify`, mặc định): `sudo /usr/local/sbin/restore-nextcloud.sh --verify [latest|<TIMESTAMP>]` — tải gói sao lưu từ `vps-nc2`, xác thực `sha256sum -c SHA256SUMS`, giải nén thử dữ liệu và nạp vào cơ sở dữ liệu tạm `nextcloud_restore_verify`, đếm bản ghi `oc_users`, `oc_filecache` và số tệp tin rồi dọn dẹp sạch mà không ảnh hưởng hệ thống đang chạy.
  - Chế độ khôi phục thảm họa (`--apply`): `sudo /usr/local/sbin/restore-nextcloud.sh --apply [latest|<TIMESTAMP>]` — dừng tạm PostgreSQL và Redis, hoán đổi `/srv/nextcloud/data` (giữ bản dự phòng `/srv/nextcloud/data.bak`), khôi phục `nextcloud_db` từ `pg_restore` và khởi động lại dịch vụ.

### 6.3. So sánh hiệu năng thực nghiệm (Nextcloud 35.0.3 vs ownCloud Infinite Scale 5.0.9)

Đo kiểm định lượng trên cùng cấu hình KVM OpenStack (`2 vCPU`, `1536 MB RAM`, cùng kịch bản WebDAV PUT/GET 10 MB & 50 MB và 20 luồng đồng thời trên loopback `127.0.0.1` để loại nhiễu mạng):

| Tiêu chí đo | Nextcloud 35.0.3 (PHP 8.3 + PG16 + Redis + NFSv4 HA) | ownCloud Infinite Scale 5.0.9 (Go Single-Binary + Local Disk) |
| --- | ---: | ---: |
| RAM hệ thống nhàn rỗi / đỉnh tải (`MB`) | `434` / `677` | `524` / `664` |
| RSS tiến trình ứng dụng nhàn rỗi / đỉnh (`MB`) | `530.1` / `808.8` | `331.6` / `456.0` |
| Độ trễ phản hồi `/status.php` trung bình / P95 (`ms`) | `9.41` / `11.72` | `3.38` / `3.98` |
| Băng thông WebDAV Upload / Download 10 MB (`MB/s`) | `12.94` / `17.40` | `66.75` / `112.17` |
| Băng thông WebDAV Upload / Download 50 MB (`MB/s`) | `15.94` / `34.99` | `69.40` / `92.87` |
| Thông lượng 20 kết nối đồng thời (`req/s` / P95 `ms`) | `203.92` / `108.95` | `409.96` / `65.38` |

Mặc dù `oCIS 5.0.9` ghi trực tiếp đĩa cục bộ nên đạt thông lượng đơn nút cao hơn, **Nextcloud 35.0.3** được chọn triển khai thực tế nhờ hỗ trợ tự nhiên kiến trúc **HA Active-Active 2 node** tách tầng dữ liệu **PostgreSQL 16 + Redis 7 + NFSv4**, tích hợp sẵn **TOTP 2FA** không cần máy chủ OIDC ngoài, hệ sinh thái ứng dụng & đồng bộ Desktop/Mobile trưởng thành và vẫn vượt xa mục tiêu SLO (`TTFB 9.41 ms << 500 ms`, `203.92 req/s`).

