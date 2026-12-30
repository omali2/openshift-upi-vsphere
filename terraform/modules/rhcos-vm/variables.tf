variable "name" { type = string }
variable "hostname" { type = string }
variable "folder" { type = string }
variable "resource_pool_id" { type = string }
variable "datastore_id" { type = string }
variable "network_id" { type = string }

variable "template" {
  description = "data.vsphere_virtual_machine des RHCOS-Templates"
  type        = any
}

variable "cpus" { type = number }
variable "memory_mb" { type = number }
variable "disk_gb" { type = number }

variable "ignition" {
  description = "Ignition-Inhalt (JSON) für guestinfo"
  type        = string
  sensitive   = true
}

variable "ip" { type = string }
variable "gateway" { type = string }
variable "netmask" { type = string }
variable "dns_servers" { type = list(string) }
variable "interface" { type = string }
