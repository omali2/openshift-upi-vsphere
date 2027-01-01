# Übersicht: So entsteht ein OpenShift-Cluster in vSphere

Du startest eine Pipeline in GitLab. Ein Runner in deinem Netz lässt Ansible und
Terraform laufen. Sie bauen aus einem Red-Hat-Template die virtuellen Maschinen
und daraus den Cluster.

Die gleiche Übersicht zum Durchklicken: [uebersicht.html](uebersicht.html)
(herunterladen und im Browser öffnen).

## Landschaft

```mermaid
flowchart TB
  DU["Du<br/>im Browser"] -->|"startet Pipeline"| GL["GitLab<br/>Code, Pipeline, Image, Terraform-State"]
  GL -->|"Jobs (Runner holt sie ab)"| RU["Runner<br/>Ansible steuert, Terraform baut VMs"]
  RU -->|"Geheimnisse"| VA["Vault<br/>Passwörter, Zertifikate"]
  RU -->|"prüft Namen"| DNS["DNS<br/>Namen zu IPs"]
  RU -->|"lädt Werkzeuge"| RH["Red Hat<br/>Werkzeuge, Images"]
  RU -->|"legt VMs an, 443"| VC["vCenter"]
  RU -->|"oc-Befehle, 6443"| LB["Load Balancer<br/>eigenes Gerät oder Helper-VM"]
  DU -->|"Konsole, 443"| LB
  subgraph VS["vSphere"]
    TE["RHCOS-Template"] -->|"klont"| BO["Bootstrap<br/>nur beim Aufbau"]
    TE -->|"klont"| MA["Master<br/>immer 3"]
    TE -->|"klont"| IN["Infra<br/>0 bis 3"]
    TE -->|"klont"| WO["Worker<br/>2 bis 4"]
    IN --> DS[("Datastore<br/>Festplatten und Volumes")]
    WO --> DS
  end
  VC -->|"steuert"| TE
  LB -->|"Ignition, 8080"| BO
  LB -->|"API"| MA
  LB -->|"Anwendungen"| IN
  LB -->|"Anwendungen"| WO
```

## Bausteine in einfachen Worten

| Baustein | Was er ist | Aufgabe im Projekt |
|---|---|---|
| GitLab | Ablage für den Code mit eingebauter Automatik (Pipeline) | Startet die Jobs und speichert den Terraform-State |
| Runner | Rechner in deinem Netz, der Jobs abholt und ausführt | Hier laufen Ansible und Terraform, Tag `ocp-vsphere` |
| Ansible | Arbeitet eine Aufgabenliste der Reihe nach ab | Steuert alles, ruft auch Terraform auf |
| Terraform | Legt Infrastruktur nach Beschreibung an | Erstellt und löscht die VMs |
| Vault | Tresor für Passwörter und Zertifikate | Liefert Geheimnisse, bekommt am Ende die Zugangsdaten |
| vCenter | Verwaltung von vSphere | Klont die VMs aus dem Template |
| DNS | Telefonbuch: Name zu IP-Adresse | Kennt `api`, `api-int`, `*.apps` und jeden Knoten |
| Load Balancer | Verteilt Anfragen auf mehrere Knoten | Eingang zum Cluster |
| Helper-VM | Optionale RHEL-VM | Load Balancer (HAProxy) und Webserver (Apache) in einem |
| Ignition | Konfiguration, die eine VM beim ersten Start liest | Macht aus einer leeren VM einen Cluster-Knoten |

## Die vier Cluster

| Cluster | Netz | Master | Infra | Worker |
|---|---|---|---|---|
| dev | 10.10.110.0/24 | 3 (.21 bis .23) | keine | 2 (.51 bis .52) |
| test | 10.10.120.0/24 | 3 (.21 bis .23) | keine | 3 (.51 bis .53) |
| schulung | 10.10.130.0/24 | 3 (.21 bis .23) | keine | 3 (.51 bis .53) |
| prod | 10.10.140.0/24 | 3 (.21 bis .23) | 3 (.41 bis .43) | 4 (.51 bis .54) |

Dazu kommt je Cluster eine Bootstrap-VM (.20), die nach dem Aufbau gelöscht
wird. Alle Adressen sind private IPs und Beispielwerte.

## Pipeline-Aktionen

▶ heißt: Der Job startet erst, wenn du klickst.

| Aktion | Zweck | Jobs |
|---|---|---|
| `install` | Cluster neu bauen | `prepare` → `plan` → ▶ `install` → `storage` → `operators` |
| `scale` | Knoten ergänzen oder entfernen | `scale-plan` → ▶ `scale` |
| `upgrade` | OpenShift aktualisieren | `upgrade-check` → ▶ `upgrade` |
| `storage` | Zertifikate, Infra und Storage neu einstellen | `storage` (läuft direkt) |
| `operators` | Operatoren und GitOps einrichten | `operators` (läuft direkt) |
| `destroy` | Alle VMs des Clusters löschen | ▶ `destroy` |

`install` muss innerhalb von 23 Stunden nach `prepare` starten, sonst sind die
Ignition-Zertifikate abgelaufen. `destroy` läuft nur, wenn `CONFIRM_DESTROY`
den Clusternamen enthält, und lässt sich nicht rückgängig machen.

## Ansible-Rollen in ihrer Reihenfolge

Das Drehbuch ist `ansible/site.yml`, jede Rolle ein Ordner in `ansible/roles/`.

1. `cluster_config`: lädt die Cluster-Datei und baut die Knotenliste
2. `vault_secrets`: holt Geheimnisse aus Vault
3. `helper`: richtet Load Balancer und Webserver ein, falls eingetragen
4. `prerequisites`: prüft Pflichtwerte und DNS
5. `tools`: lädt `openshift-install` und `oc`
6. `install_config`: schreibt `install-config.yaml`
7. `ignition`: erzeugt die Startdateien der VMs
8. `terraform`: klont Bootstrap, Master, Infra und Worker
9. `bootstrap`: wartet, bis die Master übernehmen
10. `helper`: nimmt Bootstrap aus dem Load Balancer
11. `terraform`: löscht die Bootstrap-VM
12. `csr_approve`: bestätigt die Zertifikatsanfragen der neuen Knoten
13. `install_complete`: wartet auf den fertigen Cluster, legt Zugangsdaten in Vault ab
14. `certificates`: setzt ein eigenes Zertifikat ein, falls gewünscht
15. `infra_nodes`: verlegt Router, Registry und Monitoring auf Infra-Knoten
16. `storage`: stellt `thin-csi` und die Registry ein
17. `operators`: installiert OpenShift GitOps und weitere gewählte Operatoren
18. `gitops`: verbindet Argo CD mit GitLab, siehe [gitops.md](gitops.md)

Später im Betrieb: `node_scale` (Knoten ergänzen oder entfernen) und
`cluster_upgrade` (Update).

## Verbindungen und Ports

| Von | Nach | Port und Zweck |
|---|---|---|
| Runner | GitLab, `mirror.openshift.com` | 443: Jobs, State, Werkzeuge |
| Runner | Vault | 8200 (laut Beispieladresse): Geheimnisse |
| Runner | vCenter | 443: VMs anlegen und löschen |
| Runner | DNS-Server | 53: Namen prüfen |
| Runner | Load Balancer | 6443: Befehle an den Cluster |
| Runner | Webserver, Helper-VM | 8080: `bootstrap.ign` prüfen, 22: Helper einrichten |
| Bootstrap | Webserver | 8080: `bootstrap.ign` laden |
| Knoten | Load Balancer | 22623: eigene Konfiguration, 6443: Cluster-API |
| Knoten | vCenter | 443: Volumes anlegen (CSI-Treiber) |
| Knoten | `quay.io`, `registry.redhat.io` | 443: Container-Images |
| Browser | Load Balancer | 80 und 443: Konsole und Anwendungen |

## Ordner

| Ort | Inhalt |
|---|---|
| `clusters/` | Eine Datei je Cluster: Knoten, IPs, DNS, Version, Storage |
| `ansible/inventory/group_vars/all/main.yml` | Werte für alle Cluster; die Cluster-Datei hat Vorrang |
| `ansible/*.yml` | Drehbücher: `site`, `plan`, `scale`, `upgrade`, `destroy` |
| `ansible/roles/` | 16 Rollen, je eine Teilaufgabe |
| `terraform/` | Beschreibung der VMs |
| `.gitlab-ci.yml`, `ci/` | Pipeline und Werkzeug-Image |
| `docs/` | Voraussetzungen, Vault, diese Übersicht |
| `install/` | Entsteht beim Lauf, enthält Geheimnisse, nie einchecken |

## Vor dem ersten Start

1. **Helper-VM eintragen.** `helper_hosts` ist in allen vier Cluster-Dateien leer.
   Ohne Helper legt niemand die frisch erzeugte `bootstrap.ign` auf den Webserver,
   und der Job `prepare` bricht ab.
2. **Echte Werte** für IPs, Domain, VLAN, Datastore und vCenter eintragen.
3. **DNS-Einträge und RHCOS-Template** anlegen, siehe [voraussetzungen.md](voraussetzungen.md).
4. **Runner und Vault** einrichten, siehe [vault.md](vault.md).
