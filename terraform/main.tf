data "vsphere_datacenter" "dc" {
  name = var.vsphere_datacenter
}

data "vsphere_compute_cluster" "cluster" {
  name          = var.vsphere_cluster
  datacenter_id = data.vsphere_datacenter.dc.id
}

data "vsphere_resource_pool" "pool" {
  count         = var.vsphere_resource_pool == "" ? 0 : 1
  name          = var.vsphere_resource_pool
  datacenter_id = data.vsphere_datacenter.dc.id
}

data "vsphere_datastore" "ds" {
  name          = var.vsphere_datastore
  datacenter_id = data.vsphere_datacenter.dc.id
}

data "vsphere_network" "net" {
  name          = var.vsphere_network
  datacenter_id = data.vsphere_datacenter.dc.id
}

data "vsphere_virtual_machine" "template" {
  name          = var.rhcos_template
  datacenter_id = data.vsphere_datacenter.dc.id
}

resource "vsphere_folder" "cluster" {
  count         = var.create_folder ? 1 : 0
  path          = var.vsphere_folder
  type          = "vm"
  datacenter_id = data.vsphere_datacenter.dc.id
}

locals {
  resource_pool_id = var.vsphere_resource_pool == "" ? data.vsphere_compute_cluster.cluster.resource_pool_id : data.vsphere_resource_pool.pool[0].id
  folder           = var.create_folder ? vsphere_folder.cluster[0].path : var.vsphere_folder
  cluster_domain   = "${var.cluster_name}.${var.base_domain}"

  ignition_file = {
    bootstrap = "append-bootstrap.ign"
    master    = "master.ign"
    infra     = "worker.ign" # Infra-Knoten starten als Worker und werden danach umgestellt
    worker    = "worker.ign"
  }

  # Bootstrap wird über bootstrap_enabled ein- und ausgeschaltet
  active_nodes = {
    for name, n in var.nodes : name => n
    if n.role != "bootstrap" || var.bootstrap_enabled
  }
}

module "node" {
  source   = "./modules/rhcos-vm"
  for_each = local.active_nodes

  name             = "${var.cluster_name}-${each.key}"
  hostname         = "${each.key}.${local.cluster_domain}"
  folder           = local.folder
  resource_pool_id = local.resource_pool_id
  datastore_id     = data.vsphere_datastore.ds.id
  network_id       = data.vsphere_network.net.id
  template         = data.vsphere_virtual_machine.template

  cpus      = coalesce(each.value.cpus, var.role_defaults[each.value.role].cpus)
  memory_mb = coalesce(each.value.memory_mb, var.role_defaults[each.value.role].memory_mb)
  disk_gb   = coalesce(each.value.disk_gb, var.role_defaults[each.value.role].disk_gb)

  ignition = file("${var.ignition_dir}/${local.ignition_file[each.value.role]}")

  ip          = each.value.ip
  gateway     = var.network.gateway
  netmask     = var.network.netmask
  dns_servers = var.network.dns_servers
  interface   = var.network.interface
}
