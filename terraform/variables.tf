# ---------------------------------------------------------------------------
# vCenter-Zugang
# ---------------------------------------------------------------------------
variable "vsphere_server" {
  description = "FQDN oder IP des vCenter"
  type        = string
}

variable "vsphere_user" {
  description = "vCenter-Benutzer (z. B. ocp-installer@vsphere.local)"
  type        = string
}

variable "vsphere_password" {
  description = "vCenter-Passwort. Nicht in Dateien ablegen, sondern per TF_VAR_vsphere_password setzen."
  type        = string
  sensitive   = true
}

variable "vsphere_allow_unverified_ssl" {
  description = "Selbstsignierte vCenter-Zertifikate akzeptieren"
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# vSphere-Topologie
# ---------------------------------------------------------------------------
variable "vsphere_datacenter" {
  type = string
}

variable "vsphere_cluster" {
  description = "Name des Compute-Clusters"
  type        = string
}

variable "vsphere_resource_pool" {
  description = "Pfad des Resource Pools. Leer = Root-Pool des Clusters."
  type        = string
  default     = ""
}

variable "vsphere_datastore" {
  type = string
}

variable "vsphere_network" {
  description = "Portgruppe für die Cluster-VMs"
  type        = string
}

variable "vsphere_folder" {
  description = "VM-Ordner relativ zum Datacenter (z. B. ocp/prod). Wird angelegt, wenn create_folder = true."
  type        = string
}

variable "create_folder" {
  type    = bool
  default = true
}

variable "rhcos_template" {
  description = "Name (oder Pfad) des vorbereiteten RHCOS-VM-Templates"
  type        = string
}

# ---------------------------------------------------------------------------
# Cluster
# ---------------------------------------------------------------------------
variable "cluster_name" {
  type = string
}

variable "base_domain" {
  type = string
}

variable "ignition_dir" {
  description = "Verzeichnis mit master.ign, worker.ign und append-bootstrap.ign (von Ansible erzeugt)"
  type        = string
}

variable "bootstrap_enabled" {
  description = "Bootstrap-VM anlegen. Nach bootstrap-complete auf false setzen und erneut apply ausführen."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Netzwerk (statische IPs über afterburn network-kargs)
# ---------------------------------------------------------------------------
variable "network" {
  description = "Netzwerkeinstellungen für alle Knoten"
  type = object({
    gateway     = string
    netmask     = string
    dns_servers = list(string)
    interface   = optional(string, "ens192")
  })
}

# ---------------------------------------------------------------------------
# Knoten
# ---------------------------------------------------------------------------
variable "nodes" {
  description = <<-EOT
    Alle Knoten als Map: Kurzname => Eigenschaften.
    role: bootstrap | master | infra | worker
    Der Hostname wird zu <name>.<cluster_name>.<base_domain>.
  EOT
  type = map(object({
    role      = string
    ip        = string
    cpus      = optional(number)
    memory_mb = optional(number)
    disk_gb   = optional(number)
  }))

  validation {
    condition     = alltrue([for n in values(var.nodes) : contains(["bootstrap", "master", "infra", "worker"], n.role)])
    error_message = "role muss bootstrap, master, infra oder worker sein."
  }
}

variable "role_defaults" {
  description = "Standardgrößen je Rolle (Mindestwerte laut Red Hat: Master 4 vCPU/16 GB/100 GB)"
  type = map(object({
    cpus      = number
    memory_mb = number
    disk_gb   = number
  }))
  default = {
    bootstrap = { cpus = 4, memory_mb = 16384, disk_gb = 120 }
    master    = { cpus = 8, memory_mb = 16384, disk_gb = 120 }
    infra     = { cpus = 4, memory_mb = 16384, disk_gb = 120 }
    worker    = { cpus = 8, memory_mb = 32768, disk_gb = 120 }
  }
}
