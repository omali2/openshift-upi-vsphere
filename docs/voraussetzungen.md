# Voraussetzungen für OpenShift UPI auf vSphere

Diese Punkte müssen **vor** `ansible-playbook site.yml` erfüllt sein. Das
Playbook prüft DNS automatisch (Rolle `prerequisites`), den Rest nicht.

Beispielwerte: Cluster `ocp`, Domain `example.local`, Netz `10.10.100.0/24`,
Load Balancer/Helper `10.10.100.10`.

## 1. DNS

| Eintrag | Typ | Ziel | Zweck |
|---|---|---|---|
| `api.ocp.example.local` | A | IP Load Balancer | Kubernetes API (extern) |
| `api-int.ocp.example.local` | A | IP Load Balancer | Kubernetes API (intern) |
| `*.apps.ocp.example.local` | A | IP Load Balancer | Ingress (Routen, Konsole) |
| `bootstrap.ocp.example.local` | A + PTR | 10.10.100.20 | Bootstrap |
| `master-0..2.ocp.example.local` | A + PTR | 10.10.100.21–23 | Control Plane |
| `infra-0..n.ocp.example.local` | A + PTR | 10.10.100.41… | Infra (falls vorhanden) |
| `worker-0..n.ocp.example.local` | A + PTR | 10.10.100.31… | Worker |

Diese Einträge werden **je Cluster** gebraucht (Werte aus `clusters/<name>.yml`).
Die Knotennamen ergeben sich aus `ocp_node_layout` (`master-0`, `infra-0`, `worker-0` …). PTR-Einträge
sind empfohlen; der Hostname wird zusätzlich per Kernel-Argument gesetzt.

Beispiel für BIND:

```
$ORIGIN ocp.example.local.
api        IN A 10.10.100.10
api-int    IN A 10.10.100.10
*.apps     IN A 10.10.100.10
bootstrap  IN A 10.10.100.20
master-0   IN A 10.10.100.21
master-1   IN A 10.10.100.22
master-2   IN A 10.10.100.23
worker-0   IN A 10.10.100.31
worker-1   IN A 10.10.100.32
worker-2   IN A 10.10.100.33
```

## 2. Load Balancer (Layer 4 / TCP)

| Port | Backends | Zweck |
|---|---|---|
| 6443 | Bootstrap + Master | Kubernetes API, Health-Check `GET /readyz` |
| 22623 | Bootstrap + Master | Machine Config Server (Ignition für Knoten) |
| 443 | Infra + Worker (ohne beide: Master) | Ingress HTTPS |
| 80 | Infra + Worker (ohne beide: Master) | Ingress HTTP |

Nach `bootstrap-complete` muss der Bootstrap aus den Backends 6443/22623
entfernt werden. Mit der Helper-Rolle passiert das automatisch.

Die optionale Rolle `helper` richtet HAProxy und einen Webserver auf einer
RHEL-VM ein (Inventory-Gruppe `helper`). Vorlage: `ansible/roles/helper/templates/haproxy.cfg.j2`.

## 3. Webserver für die Bootstrap-Ignition

`bootstrap.ign` ist zu groß für vSphere `guestinfo`. Die Bootstrap-VM bekommt
eine kleine `append-bootstrap.ign`, die `bootstrap.ign` per HTTP von
`ocp_bootstrap_ignition_url` lädt. Die URL muss aus dem Knotennetz erreichbar
sein. Die Helper-Rolle stellt dafür Apache auf Port 8080 bereit.

## 4. Netzwerk

- Statische IPs (werden per `guestinfo.afterburn.initrd.network-kargs` gesetzt) **oder** DHCP mit festen Reservierungen.
- Knoten müssen untereinander alle Ports erreichen (Clusternetz).
- Internetzugang zu `quay.io`, `registry.redhat.io`, `mirror.openshift.com` usw. (sonst Disconnected-Installation mit Mirror-Registry nötig, hier nicht abgedeckt).
- NTP erreichbar (Zeitabweichungen brechen Zertifikate).

## 5. vSphere

- vSphere 7.0 U2 oder neuer bzw. 8.x, VM-Hardwareversion 15 oder neuer.
- **RHCOS-Template**: OVA `rhcos-vmware.x86_64.ova` passend zur OpenShift-Version
  importiert und als Template markiert. Nicht starten, nicht anpassen.
  Download: `https://mirror.openshift.com/pub/openshift-v4/dependencies/rhcos/<4.x>/latest/`
- vCenter-Benutzer mit den Rechten aus der Red-Hat-Dokumentation
  („Required vCenter account privileges“) für VM-Anlage **und** für den vSphere-CSI-Treiber
  (Datastore, Storage-Profile, Virtual Disk anlegen/anhängen).
- `disk.EnableUUID = TRUE` auf allen VMs (setzt Terraform automatisch, Pflicht für CSI).
- Datastore mit genügend Platz: ca. 120 GB je Knoten plus Volumes für Workloads.
- Optional: vSphere Storage Policy (SPBM), wenn eigene StorageClasses gewünscht sind.

## 6. Installer-Rechner

- Linux oder macOS (Intel oder Apple Silicon) mit Ansible ≥ 2.15, Terraform ≥ 1.5, `curl`, `tar`. Die passenden openshift-install/oc-Binärdateien werden automatisch gewählt.
- Zugriff auf vCenter (443), Load Balancer (6443) und Internet (`mirror.openshift.com`).
- Pull-Secret von https://console.redhat.com/openshift/install/pull-secret
- SSH-Schlüsselpaar für den Benutzer `core`.
