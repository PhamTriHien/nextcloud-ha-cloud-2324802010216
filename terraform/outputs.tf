output "vps_nc1_floating_ip" {
  value = openstack_networking_floatingip_v2.nc1_fip.address
}

output "vps_nc2_floating_ip" {
  value = openstack_networking_floatingip_v2.nc2_fip.address
}

output "vps_nc1_ips" {
  value = {
    service = "192.168.100.21"
    data    = "10.10.20.21"
  }
}

output "vps_nc2_ips" {
  value = {
    service = "192.168.100.22"
    data    = "10.10.20.22"
  }
}

output "vps_db_data_ip" {
  value = "10.10.20.10"
}
