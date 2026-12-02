terraform {
  required_version = ">= 1.5.0"
  required_providers {
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "~> 2.1"
    }
  }
}

provider "openstack" {
  auth_url            = var.os_auth_url
  tenant_name         = var.os_project_name
  user_name           = var.os_username
  password            = var.os_password
  region              = var.os_region_name
  user_domain_name    = "Default"
  project_domain_name = "Default"
}
