locals {
  # Kernel-Argumente für statische IP im initramfs (afterburn)
  # Format: ip=<ip>::<gw>:<netmask>:<hostname>:<iface>:none nameserver=<dns>
  network_kargs = join(" ", concat(
    ["ip=${var.ip}::${var.gateway}:${var.netmask}:${var.hostname}:${var.interface}:none"],
    [for d in var.dns_servers : "nameserver=${d}"]
  ))
}

resource "vsphere_virtual_machine" "vm" {
  name             = var.name
  folder           = var.folder
  resource_pool_id = var.resource_pool_id
  datastore_id     = var.datastore_id

  num_cpus            = var.cpus
  memory              = var.memory_mb
  guest_id            = var.template.guest_id
  firmware            = var.template.firmware
  scsi_type           = var.template.scsi_type
  enable_disk_uuid    = true # Pflicht für vSphere CSI (disk.EnableUUID)
  latency_sensitivity = "normal"

  # RHCOS meldet die IP erst nach Ignition. Terraform soll nicht warten.
  wait_for_guest_net_timeout  = 0
  wait_for_guest_ip_timeout   = 0
  wait_for_guest_net_routable = false

  network_interface {
    network_id   = var.network_id
    adapter_type = var.template.network_interface_types[0]
  }

  disk {
    label            = "disk0"
    size             = max(var.disk_gb, var.template.disks[0].size)
    thin_provisioned = true
    eagerly_scrub    = false
  }

  clone {
    template_uuid = var.template.id
  }

  extra_config = {
    "guestinfo.ignition.config.data"           = base64encode(var.ignition)
    "guestinfo.ignition.config.data.encoding"  = "base64"
    "guestinfo.afterburn.initrd.network-kargs" = local.network_kargs
    "stealclock.enable"                        = "TRUE"
  }

  lifecycle {
    # Ignition wird nur beim ersten Boot gelesen. Neue Ignition-Dateien
    # (z. B. nach erneutem create ignition-configs) sollen keine VMs ersetzen.
    ignore_changes = [extra_config, clone]
  }
}
