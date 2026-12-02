data "openstack_networking_network_v2" "public" {
  name     = "public"
  external = true
}

data "openstack_images_image_v2" "ubuntu" {
  name        = var.image_name
  most_recent = true
}

resource "openstack_compute_keypair_v2" "lab_kp" {
  name       = "kp-2324802010216"
  public_key = var.ssh_public_key
}

resource "openstack_compute_flavor_v2" "app_node" {
  name      = "m1.cloud.app"
  ram       = 1536
  vcpus     = 2
  disk      = 15
  is_public = true
}

resource "openstack_compute_flavor_v2" "data_node" {
  name      = "m1.cloud.data"
  ram       = 1280
  vcpus     = 2
  disk      = 15
  is_public = true
}

# Zone 1: Service Network (Nextcloud HA App + Uptime Kuma)
resource "openstack_networking_network_v2" "service" {
  name           = "net-service-2324802010216"
  admin_state_up = true
}

resource "openstack_networking_subnet_v2" "service" {
  name            = "sub-service-2324802010216"
  network_id      = openstack_networking_network_v2.service.id
  cidr            = "192.168.100.0/24"
  ip_version      = 4
  gateway_ip      = "192.168.100.1"
  enable_dhcp     = true
  dns_nameservers = ["1.1.1.1", "8.8.8.8"]

  allocation_pool {
    start = "192.168.100.100"
    end   = "192.168.100.200"
  }
}

# Zone 2: Isolated Data Network (PostgreSQL + Redis + NFSv4)
resource "openstack_networking_network_v2" "data" {
  name           = "net-data-2324802010216"
  admin_state_up = true
}

resource "openstack_networking_subnet_v2" "data" {
  name            = "sub-data-2324802010216"
  network_id      = openstack_networking_network_v2.data.id
  cidr            = "10.10.20.0/24"
  ip_version      = 4
  gateway_ip      = "10.10.20.1"
  enable_dhcp     = true
  dns_nameservers = ["1.1.1.1", "8.8.8.8"]

  allocation_pool {
    start = "10.10.20.100"
    end   = "10.10.20.200"
  }
}

# Virtual Router connecting Service + Data subnets to External Network (SNAT + FIP)
resource "openstack_networking_router_v2" "cloud_router" {
  name                = "router-cloud-2324802010216"
  admin_state_up      = true
  external_network_id = data.openstack_networking_network_v2.public.id
}

resource "openstack_networking_router_interface_v2" "service_if" {
  router_id = openstack_networking_router_v2.cloud_router.id
  subnet_id = openstack_networking_subnet_v2.service.id
}

resource "openstack_networking_router_interface_v2" "data_if" {
  router_id = openstack_networking_router_v2.cloud_router.id
  subnet_id = openstack_networking_subnet_v2.data.id
}

# Layer-1 Firewall: OpenStack Security Groups
resource "openstack_networking_secgroup_v2" "sg_service" {
  name                 = "sg-service-2324802010216"
  description          = "Layer-1 Firewall for Service Zone (Nextcloud HA & Status)"
  delete_default_rules = true
}

resource "openstack_networking_secgroup_rule_v2" "svc_egress_all" {
  direction         = "egress"
  ethertype         = "IPv4"
  security_group_id = openstack_networking_secgroup_v2.sg_service.id
}

resource "openstack_networking_secgroup_rule_v2" "svc_http_bootstrap" {
  for_each          = var.enable_bootstrap_access ? toset(["8080", "8082"]) : toset([])
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = tonumber(each.value)
  port_range_max    = tonumber(each.value)
  remote_ip_prefix  = "172.24.4.1/32"
  security_group_id = openstack_networking_secgroup_v2.sg_service.id
}

resource "openstack_networking_secgroup_rule_v2" "svc_internal_ha" {
  for_each = {
    "kuma_to_nc1_8080"  = { cidr = "10.10.20.22/32", port = 8080 }
    "nc1_to_nc2_8082"   = { cidr = "10.10.20.21/32", port = 8082 }
    "db_to_nc2_backup"  = { cidr = "10.10.20.10/32", port = 22 }
  }
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = each.value.port
  port_range_max    = each.value.port
  remote_ip_prefix  = each.value.cidr
  security_group_id = openstack_networking_secgroup_v2.sg_service.id
}

resource "openstack_networking_secgroup_rule_v2" "svc_tailscale_udp" {
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "udp"
  port_range_min    = 41641
  port_range_max    = 41641
  remote_ip_prefix  = "0.0.0.0/0"
  security_group_id = openstack_networking_secgroup_v2.sg_service.id
}

locals {
  svc_admin_cidrs = concat(
    ["100.64.0.0/10"],
    var.enable_bootstrap_access ? ["172.24.4.1/32", "192.168.40.50/32", "192.168.100.0/24", "10.10.20.0/24"] : []
  )
  svc_admin_pairs = setproduct(local.svc_admin_cidrs, ["22", "8443", "8444"])

  data_ssh_cidrs = concat(
    ["100.64.0.0/10"],
    var.enable_bootstrap_access ? ["10.10.20.21/32"] : []
  )
}

resource "openstack_networking_secgroup_rule_v2" "svc_admin_vpn" {
  for_each = {
    for idx, p in local.svc_admin_pairs : "${replace(p[0], "/", "_")}_${p[1]}" => p
  }
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = tonumber(each.value[1])
  port_range_max    = tonumber(each.value[1])
  remote_ip_prefix  = each.value[0]
  security_group_id = openstack_networking_secgroup_v2.sg_service.id
}

resource "openstack_networking_secgroup_rule_v2" "svc_icmp_internal" {
  for_each          = toset(["192.168.100.0/24", "10.10.20.0/24", "172.24.4.1/32", "100.64.0.0/10"])
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "icmp"
  remote_ip_prefix  = each.value
  security_group_id = openstack_networking_secgroup_v2.sg_service.id
}

resource "openstack_networking_secgroup_v2" "sg_data" {
  name                 = "sg-data-2324802010216"
  description          = "Layer-1 Firewall for Isolated Data Zone (PostgreSQL, Redis, NFSv4)"
  delete_default_rules = true
}

resource "openstack_networking_secgroup_rule_v2" "data_egress_all" {
  direction         = "egress"
  ethertype         = "IPv4"
  security_group_id = openstack_networking_secgroup_v2.sg_data.id
}

# Strict DB/Redis/NFS isolation: ONLY sg-service instances may connect
resource "openstack_networking_secgroup_rule_v2" "data_from_service_sg" {
  for_each          = toset(["5432", "6379", "2049"])
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = tonumber(each.value)
  port_range_max    = tonumber(each.value)
  remote_group_id   = openstack_networking_secgroup_v2.sg_service.id
  security_group_id = openstack_networking_secgroup_v2.sg_data.id
}

resource "openstack_networking_secgroup_rule_v2" "data_tailscale_udp" {
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "udp"
  port_range_min    = 41641
  port_range_max    = 41641
  remote_ip_prefix  = "0.0.0.0/0"
  security_group_id = openstack_networking_secgroup_v2.sg_data.id
}

resource "openstack_networking_secgroup_rule_v2" "data_ssh_vpn" {
  for_each          = toset(local.data_ssh_cidrs)
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = 22
  port_range_max    = 22
  remote_ip_prefix  = each.value
  security_group_id = openstack_networking_secgroup_v2.sg_data.id
}

resource "openstack_networking_secgroup_rule_v2" "data_icmp_internal" {
  for_each          = toset(["10.10.20.0/24", "100.64.0.0/10"])
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "icmp"
  remote_ip_prefix  = each.value
  security_group_id = openstack_networking_secgroup_v2.sg_data.id
}

# Fixed Neutron Ports
resource "openstack_networking_port_v2" "nc1_svc" {
  name               = "port-nc1-svc"
  network_id         = openstack_networking_network_v2.service.id
  admin_state_up     = true
  security_group_ids = [openstack_networking_secgroup_v2.sg_service.id]
  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.service.id
    ip_address = "192.168.100.21"
  }
}

resource "openstack_networking_port_v2" "nc1_data" {
  name               = "port-nc1-data"
  network_id         = openstack_networking_network_v2.data.id
  admin_state_up     = true
  security_group_ids = [openstack_networking_secgroup_v2.sg_service.id]
  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.data.id
    ip_address = "10.10.20.21"
  }
}

resource "openstack_networking_port_v2" "nc2_svc" {
  name               = "port-nc2-svc"
  network_id         = openstack_networking_network_v2.service.id
  admin_state_up     = true
  security_group_ids = [openstack_networking_secgroup_v2.sg_service.id]
  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.service.id
    ip_address = "192.168.100.22"
  }
}

resource "openstack_networking_port_v2" "nc2_data" {
  name               = "port-nc2-data"
  network_id         = openstack_networking_network_v2.data.id
  admin_state_up     = true
  security_group_ids = [openstack_networking_secgroup_v2.sg_service.id]
  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.data.id
    ip_address = "10.10.20.22"
  }
}

resource "openstack_networking_port_v2" "db_data" {
  name               = "port-db-data"
  network_id         = openstack_networking_network_v2.data.id
  admin_state_up     = true
  security_group_ids = [openstack_networking_secgroup_v2.sg_data.id]
  fixed_ip {
    subnet_id  = openstack_networking_subnet_v2.data.id
    ip_address = "10.10.20.10"
  }
}

# Floating IPs for Service Nodes only (vps-db never receives a Floating IP)
resource "openstack_networking_floatingip_v2" "nc1_fip" {
  pool    = data.openstack_networking_network_v2.public.name
  port_id = openstack_networking_port_v2.nc1_svc.id
  depends_on = [openstack_networking_router_interface_v2.service_if]
}

resource "openstack_networking_floatingip_v2" "nc2_fip" {
  pool    = data.openstack_networking_network_v2.public.name
  port_id = openstack_networking_port_v2.nc2_svc.id
  depends_on = [openstack_networking_router_interface_v2.service_if]
}

# 3 OpenStack KVM Instances
resource "openstack_compute_instance_v2" "vps_nc1" {
  name        = "vps-nc1-2324802010216"
  image_id    = data.openstack_images_image_v2.ubuntu.id
  flavor_id   = openstack_compute_flavor_v2.app_node.id
  key_pair    = openstack_compute_keypair_v2.lab_kp.name
  user_data = <<-EOF
    #cloud-config
    hostname: vps-nc1-2324802010216
    manage_etc_hosts: true
    users:
      - name: phamtrihien
        groups: [adm, sudo]
        shell: /bin/bash
        sudo: ["ALL=(ALL) NOPASSWD:ALL"]
        ssh_authorized_keys:
          - ${var.ssh_public_key}
          - ${var.controller_ssh_public_key}
    ssh_pwauth: false
    disable_root: true
    write_files:
      - path: /usr/local/sbin/fix-data-nic-metric.py
        permissions: "0755"
        content: |
          import yaml
          from pathlib import Path
          p = Path("/etc/netplan/50-cloud-init.yaml")
          if p.exists():
              cfg = yaml.safe_load(p.read_text()) or {}
              eths = cfg.get("network", {}).get("ethernets", {})
              target_mac = "${openstack_networking_port_v2.nc1_data.mac_address}".lower()
              for name, item in eths.items():
                  mac = str((item or {}).get("match", {}).get("macaddress", "")).lower()
                  if mac == target_mac:
                      item["dhcp4-overrides"] = {"use-routes": False, "use-dns": False}
              p.write_text(yaml.safe_dump(cfg, sort_keys=False))
    runcmd:
      - python3 /usr/local/sbin/fix-data-nic-metric.py
      - netplan apply
  EOF

  network {
    port = openstack_networking_port_v2.nc1_svc.id
  }
  network {
    port = openstack_networking_port_v2.nc1_data.id
  }

  depends_on = [
    openstack_networking_router_interface_v2.service_if,
    openstack_networking_router_interface_v2.data_if,
  ]
}

resource "openstack_compute_instance_v2" "vps_nc2" {
  name        = "vps-nc2-2324802010216"
  image_id    = data.openstack_images_image_v2.ubuntu.id
  flavor_id   = openstack_compute_flavor_v2.app_node.id
  key_pair    = openstack_compute_keypair_v2.lab_kp.name
  user_data = <<-EOF
    #cloud-config
    hostname: vps-nc2-2324802010216
    manage_etc_hosts: true
    users:
      - name: phamtrihien
        groups: [adm, sudo]
        shell: /bin/bash
        sudo: ["ALL=(ALL) NOPASSWD:ALL"]
        ssh_authorized_keys:
          - ${var.ssh_public_key}
          - ${var.controller_ssh_public_key}
    ssh_pwauth: false
    disable_root: true
    write_files:
      - path: /usr/local/sbin/fix-data-nic-metric.py
        permissions: "0755"
        content: |
          import yaml
          from pathlib import Path
          p = Path("/etc/netplan/50-cloud-init.yaml")
          if p.exists():
              cfg = yaml.safe_load(p.read_text()) or {}
              eths = cfg.get("network", {}).get("ethernets", {})
              target_mac = "${openstack_networking_port_v2.nc2_data.mac_address}".lower()
              for name, item in eths.items():
                  mac = str((item or {}).get("match", {}).get("macaddress", "")).lower()
                  if mac == target_mac:
                      item["dhcp4-overrides"] = {"use-routes": False, "use-dns": False}
              p.write_text(yaml.safe_dump(cfg, sort_keys=False))
    runcmd:
      - python3 /usr/local/sbin/fix-data-nic-metric.py
      - netplan apply
  EOF

  network {
    port = openstack_networking_port_v2.nc2_svc.id
  }
  network {
    port = openstack_networking_port_v2.nc2_data.id
  }

  depends_on = [
    openstack_networking_router_interface_v2.service_if,
    openstack_networking_router_interface_v2.data_if,
  ]
}

resource "openstack_compute_instance_v2" "vps_db" {
  name        = "vps-db-2324802010216"
  image_id    = data.openstack_images_image_v2.ubuntu.id
  flavor_id   = openstack_compute_flavor_v2.data_node.id
  key_pair    = openstack_compute_keypair_v2.lab_kp.name
  user_data = <<-EOF
    #cloud-config
    hostname: vps-db-2324802010216
    manage_etc_hosts: true
    users:
      - name: phamtrihien
        groups: [adm, sudo]
        shell: /bin/bash
        sudo: ["ALL=(ALL) NOPASSWD:ALL"]
        ssh_authorized_keys:
          - ${var.ssh_public_key}
          - ${var.controller_ssh_public_key}
    ssh_pwauth: false
    disable_root: true
  EOF

  network {
    port = openstack_networking_port_v2.db_data.id
  }

  depends_on = [
    openstack_networking_router_interface_v2.data_if,
  ]
}
