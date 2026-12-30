output "nodes" {
  description = "Angelegte VMs mit Rolle und IP"
  value = {
    for name, m in module.node : name => {
      vm   = m.vm_name
      ip   = var.nodes[name].ip
      role = var.nodes[name].role
    }
  }
}
