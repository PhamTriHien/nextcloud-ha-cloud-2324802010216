variable "os_auth_url" {
  type    = string
  default = "http://192.168.40.50/identity/v3"
}

variable "os_project_name" {
  type    = string
  default = "admin"
}

variable "os_username" {
  type    = string
  default = "admin"
}

variable "os_password" {
  type      = string
  sensitive = true
}

variable "os_region_name" {
  type    = string
  default = "RegionOne"
}

variable "ssh_public_key" {
  type = string
}

variable "controller_ssh_public_key" {
  type = string
}

variable "image_name" {
  type    = string
  default = "ubuntu-24.04-cloud"
}

variable "enable_bootstrap_access" {
  type        = bool
  description = "Allow OpenStack host IP (172.24.4.1/32 & 192.168.40.50/32) during initial Ansible provisioning; set false after Tailscale VPN joins."
  default     = true
}
