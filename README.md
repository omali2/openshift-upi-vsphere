# OpenShift UPI auf vSphere mit Ansible und Terraform

Automatisierte Installation eines Red Hat OpenShift Clusters als VMs auf
vSphere (User Provisioned Infrastructure). Die VMs werden per **Terraform**
aus einem vorbereiteten **RHCOS-Template** geklont und bekommen ihre
Ignition-Konfiguration über `guestinfo`. **Ansible** steuert den gesamten
Ablauf: install-config, Ignition, Terraform, Bootstrap, CSR-Freigabe und
Storage (vSphere CSI, Standard-StorageClass, Image Registry).

**Mehrere Cluster:** Jeder Cluster ist in einer eigenen Datei unter
`clusters/` vordefiniert (`dev`, `test`, `schulung`, `prod`). Dort stehen
Anzahl und Größe der Master-, Infra- und Worker-Knoten, DNS, Netz, das
Red-Hat-Template, die OpenShift-Version, das vSphere-Ziel und Storage.
Gewählt wird der Cluster mit `-e cluster=<name>` bzw. in GitLab mit `CLUSTER`.

**Secrets und Zertifikate** (vCenter-Passwort, Pull-Secret, SSH-Schlüssel,
CA-Zertifikate, Ingress-Zertifikat) kommen aus **HashiCorp Vault**. Nach der
Installation werden kubeconfig und kubeadmin-Passwort dort abgelegt.
Einrichtung: [docs/vault.md](docs/vault.md).

**Neu hier?** Schaubilder und Erklärungen in einfachen Worten:
[docs/uebersicht.md](docs/uebersicht.md).

Ausführen lässt sich alles **lokal** (Mac/Linux, Abschnitt *Anleitung*) oder
als **GitLab-Pipeline** (Abschnitt *GitLab-Pipeline*).

Ziel-Versionen: OpenShift 4.14 bis 4.18+ (install-config im
`vcenters`/`failureDomains`-Format).

## Ablauf

```
ansible-playbook site.yml -e cluster=dev
 │
 ├─ 0 cluster_config    clusters/dev.yml laden, Knotenliste erzeugen
 ├─ 1 helper            (optional) HAProxy + Apache für bootstrap.ign
 ├─ 2 prerequisites     Variablen und DNS prüfen
 │    tools             openshift-install + oc herunterladen
 │    install_config    install-config.yaml aus Vorlage
 │    ignition          Manifeste, Machine-API-Dateien entfernen, Ignition, append-bootstrap.ign
 │    terraform         VMs anlegen: bootstrap, 3 master, n infra, n worker
 │    bootstrap         openshift-install wait-for bootstrap-complete
 ├─ 3 helper            Bootstrap aus dem Load Balancer nehmen
 └─ 4 terraform         Bootstrap-VM löschen (bootstrap_enabled=false)
      csr_approve       CSRs der Worker freigeben, bis alle Knoten Ready sind
      install_complete  openshift-install wait-for install-complete
      infra_nodes       Infra-Knoten: MachineConfigPool, Label, Taint, Router/Registry/Monitoring verlagern
      storage           vSphere CSI prüfen, Default-StorageClass, Registry-PVC, Funktionstest
      operators         Operatoren installieren (OpenShift GitOps u. a.)
      gitops            Argo CD mit GitLab verbinden, ApplicationSet anlegen
```

## Verzeichnisstruktur

```
.
├── README.md
├── clusters/                        EINE DATEI JE CLUSTER
│   ├── dev.yml
│   ├── test.yml
│   ├── schulung.yml
│   └── prod.yml
├── docs/uebersicht.md              Schaubilder: Landschaft, Ablauf, Ordner (auch als .html)
├── docs/voraussetzungen.md          DNS, Load Balancer, vSphere, Rechte
├── docs/vault.md                    HashiCorp Vault: Pfade, Policies, Anmeldung
├── terraform/
│   ├── versions.tf                  Provider hashicorp/vsphere ~> 2.9
│   ├── variables.tf                 alle Terraform-Variablen
│   ├── main.tf                      Datenquellen, Ordner, Knoten (for_each)
│   ├── outputs.tf
│   ├── terraform.tfvars.example     für Nutzung ohne Ansible
│   └── modules/rhcos-vm/            eine VM: Klon, guestinfo-Ignition, statische IP
├── .gitlab-ci.yml                   GitLab-Pipeline
├── ci/
│   ├── Containerfile                Werkzeug-Image für die Pipeline
│   └── env.sh                       Vorbereitung je Job (State-Zugang, SSH, kubeconfig)
└── ansible/
    ├── ansible.cfg
    ├── .ansible-lint
    ├── requirements.yml             ansible.posix, community.general (nur Helper)
    ├── site.yml                     Gesamtablauf
    ├── plan.yml                     terraform plan (ändert nichts)
    ├── scale.yml                    Knoten hinzufügen/entfernen
    ├── upgrade.yml                  Cluster-Update (Patch/Minor)
    ├── destroy.yml                  alle VMs löschen (mit Bestätigung)
    ├── inventory/
    │   ├── hosts.yml                installer (localhost), helper (optional)
    │   └── group_vars/all/
    │       ├── main.yml             gemeinsame Standardwerte aller Cluster
    │       └── vault.yml.example    nur ohne HashiCorp Vault (Ansible-Vault)
    └── roles/ cluster_config, prerequisites, tools, install_config, ignition,
               terraform, bootstrap, csr_approve, install_complete,
               infra_nodes, storage, helper, node_scale, cluster_upgrade,
               vault_secrets, certificates, operators, gitops
```

Erzeugte Dateien landen je Cluster in `install/<cluster>/` (kubeconfig,
Ignition), der lokale Terraform-State in `install/state/<cluster>/` und die
Werkzeuge in `install/bin/`.
Dieses Verzeichnis enthält Geheimnisse und ist in `.gitignore`.

## Anleitung: Schritt für Schritt ausführen

Alle Befehle werden im Terminal auf dem Installer-Rechner ausgeführt
(macOS oder Linux). Das Projekt liegt z. B. unter
`~/Documents/openshift-installer`.

### Schritt 1: Werkzeuge installieren

**macOS (mit Homebrew):**

```bash
# Homebrew, falls noch nicht vorhanden: https://brew.sh
brew install ansible
brew tap hashicorp/tap
brew install hashicorp/tap/terraform

# Optional, aber hilfreich für vSphere: govc
brew install govc

# Prüfen
ansible --version      # 2.15 oder neuer
terraform version      # 1.5 oder neuer
```

**RHEL/Fedora:**

```bash
sudo dnf install -y ansible-core curl tar
# Terraform: https://developer.hashicorp.com/terraform/install
```

Hinweis macOS: `openshift-install` und `oc` werden vom Playbook automatisch
in der passenden Mac-Version (Intel oder Apple Silicon) nach `install/bin/`
heruntergeladen. Beim ersten Start kann macOS die Dateien blockieren
(„nicht verifizierter Entwickler“). Dann einmalig ausführen:

```bash
xattr -d com.apple.quarantine install/bin/openshift-install install/bin/oc
```

### Schritt 2: Ansible-Collections installieren

```bash
cd ~/Documents/openshift-installer/ansible
ansible-galaxy collection install -r requirements.yml
```

(Nur für die optionale Helper-Rolle nötig, schadet aber nicht.)

### Schritt 3: Voraussetzungen in der Umgebung schaffen

Siehe [docs/voraussetzungen.md](docs/voraussetzungen.md). Kurz:

1. **DNS-Einträge** für `api`, `api-int`, `*.apps` und alle Knoten anlegen.
2. **Load Balancer** für die Ports 6443, 22623, 80, 443 bereitstellen
   (oder die Helper-Rolle nutzen, siehe Schritt 6).
3. **Webserver** für `bootstrap.ign` bereitstellen (oder Helper-Rolle).
4. **RHCOS-Template** in vSphere anlegen:
   - OVA herunterladen, Version passend zu `ocp_release`:
     `https://mirror.openshift.com/pub/openshift-v4/x86_64/dependencies/rhcos/4.18/latest/rhcos-vmware.x86_64.ova`
   - In vCenter: *Deploy OVF Template* → Datastore, Netzwerk wählen →
     **nicht einschalten** → Rechtsklick → *Template → Convert to Template*.
   - Oder mit govc:
     ```bash
     export GOVC_URL=vcenter.example.local GOVC_USERNAME=... GOVC_PASSWORD=... GOVC_INSECURE=1
     govc import.ova -ds=ds-ocp-01 -name=rhcos-4.18-template rhcos-vmware.x86_64.ova
     govc vm.markastemplate rhcos-4.18-template
     ```
5. **vCenter-Benutzer** mit den nötigen Rechten (VM anlegen und vSphere CSI).

### Schritt 4: Pull-Secret und SSH-Schlüssel

```bash
# Pull-Secret herunterladen von:
#   https://console.redhat.com/openshift/install/pull-secret
# und speichern, z. B.:
mkdir -p ~/.openshift
mv ~/Downloads/pull-secret.txt ~/.openshift/pull-secret.json

# SSH-Schlüssel für den Benutzer "core" (falls noch keiner existiert)
ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519
```

### Schritt 5: Cluster-Datei anpassen

Für jeden Cluster gibt es eine Datei in `clusters/`. Die Datei des
gewünschten Clusters öffnen, z. B. `clusters/dev.yml`:

```bash
cd ~/Documents/openshift-installer
open -e clusters/dev.yml     # macOS TextEdit, oder: vi clusters/dev.yml
```

| Bereich | Variablen |
|---|---|
| Identität/DNS | `ocp_cluster_name`, `ocp_base_domain`, `ocp_node_dns_servers` |
| Version/Template | `ocp_release` (z. B. `4.18.12`), `vsphere_rhcos_template` |
| vSphere-Ziel | `vsphere_datacenter`, `vsphere_cluster`, `vsphere_resource_pool`, `vsphere_datastore`, `vsphere_network`, `vsphere_folder` |
| Netz | `ocp_machine_network_cidr`, `ocp_node_gateway`, `ocp_node_netmask` |
| Knoten | `ocp_node_layout`: je Knoten Name und IP, Größe je Rolle (`size`) für `master`, `infra`, `worker` |
| Load Balancer | `helper_hosts`, `ocp_bootstrap_ignition_url` |
| Storage | `ocp_registry_storage_size`, `ocp_extra_storage_classes` |

Ein vollständig kommentiertes Beispiel mit IP-Plan, DNS-Einträgen und
Load-Balancer-Ports steht in
[clusters/beispiel.yml.example](clusters/beispiel.yml.example).

Beispiel Knoten (jeder Knoten mit Name und fester IP):

```yaml
ocp_node_layout:
  bootstrap: { ip: 10.10.140.20 }
  master:
    size: { cpus: 16, memory_mb: 32768, disk_gb: 120 }
    nodes:
      master-0: { ip: 10.10.140.21 }
      master-1: { ip: 10.10.140.22 }
      master-2: { ip: 10.10.140.23 }
  infra:
    size: { cpus: 8, memory_mb: 32768, disk_gb: 200 }
    nodes:
      infra-0: { ip: 10.10.140.41 }
      infra-1: { ip: 10.10.140.42 }
      infra-2: { ip: 10.10.140.43 }
  worker:
    size: { cpus: 16, memory_mb: 65536, disk_gb: 120 }
    nodes:
      worker-0: { ip: 10.10.140.51 }
      worker-1: { ip: 10.10.140.52 }
      worker-2: { ip: 10.10.140.53 }
      worker-3: { ip: 10.10.140.54, memory_mb: 131072 }   # eigene Größe
```

- `size` gilt für alle Knoten der Rolle, ein Knoten kann einzelne Werte
  überschreiben.
- Der Knotenname ist auch der VM- und DNS-Name
  (`<name>.<ocp_cluster_name>.<ocp_base_domain>`, A- und PTR-Eintrag).
- `infra: { nodes: {} }` heißt: keine Infra-Knoten.
- Geprüft wird: genau 3 Master, keine doppelten Namen oder IPs, gültige
  IPv4-Adressen und Namen (Kleinbuchstaben, Ziffern, `-`).

Werte, die für **alle** Cluster gleich sind (vCenter-Adresse, Benutzer,
Pfad zu Pull-Secret und SSH-Schlüssel), stehen in
`ansible/inventory/group_vars/all/main.yml`. Dort `vsphere_server`,
`vsphere_user`, `ocp_ssh_public_key_file` und `ocp_pull_secret_file`
(z. B. `~/.openshift/pull-secret.json`) setzen. Ein Wert in der
Cluster-Datei hat immer Vorrang.

**Neuen Cluster anlegen:** das Beispiel kopieren, z. B.
`cp clusters/beispiel.yml.example clusters/abnahme.yml`, und anpassen. Für GitLab den
Namen zusätzlich in `.gitlab-ci.yml` bei `CLUSTER` → `options` eintragen.

### Schritt 6 (optional): Helper-VM für Load Balancer und Webserver

Wenn es noch keinen Load Balancer und Webserver gibt: je Cluster eine
RHEL-8/9-VM bereitstellen (IP = Ziel von `api`, `api-int`, `*.apps`) und in
der Cluster-Datei eintragen:

```yaml
helper_hosts: [lb-dev.example.local]
```

Der SSH-Benutzer ist `root` (änderbar in `ansible/inventory/hosts.yml`).

`ocp_bootstrap_ignition_url` dann auf `http://<helper-ip>:8080/ignition/bootstrap.ign`
setzen. Das Playbook richtet HAProxy und Apache automatisch ein.

### Schritt 7: Secrets in HashiCorp Vault ablegen und anmelden

Die Secrets liegen in Vault (KV v2) unter `secret/openshift/common` (für
alle Cluster) und `secret/openshift/<cluster>` (je Cluster). Welche
Schlüssel es gibt und wie man Vault einrichtet, steht in
[docs/vault.md](docs/vault.md). Kurz:

```bash
pip3 install hvac                                   # Python-Bibliothek für Vault
export VAULT_ADDR=https://vault.example.local:8200
export VAULT_CACERT=~/vault-ca.pem                  # falls Vault eine eigene CA hat
vault login -method=oidc                            # oder: -method=ldap username=...

vault kv put secret/openshift/common \
  pull_secret=@$HOME/.openshift/pull-secret.json \
  ssh_public_key=@$HOME/.ssh/id_ed25519.pub \
  vsphere_ca_cert=@vcenter-ca.pem
vault kv put secret/openshift/dev vsphere_password='...'
```

Die Playbooks melden sich lokal mit dem Token aus `vault login`
(`~/.vault-token` oder `VAULT_TOKEN`) an. Eine Abfrage des Vault-Passworts
(`--ask-vault-pass`) ist dann nicht mehr nötig.

**Ohne HashiCorp Vault** geht es weiter wie bisher mit Ansible-Vault:
`export OCP_SECRETS_BACKEND=local`, dann

```bash
cd ~/Documents/openshift-installer/ansible
cp inventory/group_vars/all/vault.yml.example inventory/group_vars/all/vault.yml
vi inventory/group_vars/all/vault.yml          # vault_vsphere_password eintragen
ansible-vault encrypt inventory/group_vars/all/vault.yml
```

und bei jedem Lauf `--ask-vault-pass` angeben.

### Schritt 8: Prüflauf

```bash
ansible-playbook site.yml -e cluster=dev --tags prereq
```

Das prüft die Variablen und das DNS und lädt `openshift-install` und `oc`
herunter. Erst weitermachen, wenn dieser Lauf ohne Fehler durchläuft.

### Schritt 9: Installation starten

```bash
ansible-playbook site.yml -e cluster=dev
```

Dauer: etwa 60 bis 90 Minuten. Was passiert:

1. Helper einrichten (falls vorhanden)
2. install-config und Ignition erzeugen (`install/<cluster>/`)
3. VMs per Terraform anlegen und einschalten
4. Auf `bootstrap-complete` warten (bis 40 Min.)
5. Bootstrap aus dem Load Balancer nehmen und die VM löschen
6. CSRs der Worker/Infra-Knoten freigeben, bis alle Knoten `Ready` sind
7. Auf `install-complete` warten (bis 40 Min.)
8. Infra-Knoten einrichten (falls vorhanden): Router, Registry, Monitoring dorthin verlagern
9. Storage konfigurieren: `thin-csi` als Standard, Registry auf PVC, Funktionstest

Den Fortschritt in vCenter verfolgen: die VM-Konsolen zeigen den
RHCOS-Start; nach einigen Minuten erscheinen die Login-Prompts mit Hostnamen.

Bricht ein Schritt ab, kann das Playbook einfach erneut gestartet werden
oder ab einer Phase weiterlaufen, z. B.:

```bash
ansible-playbook site.yml -e cluster=dev --tags csr,complete,certs,infra,storage,operators,gitops
```

### Schritt 10: Ergebnis prüfen und anmelden

```bash
cd ~/Documents/openshift-installer
export KUBECONFIG=$PWD/install/dev/auth/kubeconfig     # "dev" = gewählter Cluster
export PATH=$PWD/install/bin:$PATH

oc get nodes                 # Rollen master, infra, worker
oc get mcp                   # Pools master, infra, worker
oc get clusterversion
oc get clusteroperators
oc get storageclass          # thin-csi (default)
oc get pvc -n openshift-image-registry

cat install/dev/auth/kubeadmin-password
```

Konsole im Browser: `https://console-openshift-console.apps.<cluster>.<domain>`
mit Benutzer `kubeadmin` und dem Passwort von oben.

### Cluster wieder löschen

```bash
cd ~/Documents/openshift-installer/ansible
ansible-playbook destroy.yml -e cluster=dev
# zur Bestätigung "dev" eingeben
rm -rf ../install/dev ../install/state/dev   # Ignition, Zertifikate und State entfernen
```

DNS, Load Balancer und Template bleiben erhalten.

## GitLab-Pipeline

Die gleiche Automatisierung läuft auch als GitLab-Pipeline (`.gitlab-ci.yml`).
Secrets und Zertifikate holt jeder Job aus **HashiCorp Vault** (Anmeldung
per GitLab-JWT, eine Vault-Rolle je Cluster), der Terraform-State liegt im
**GitLab-managed Terraform State**.

### Pipeline starten: Aktion wählen

Ein Push oder Merge Request prüft nur den Code (`validate`, `lint`). Alles,
was am Cluster etwas tut, startest du über
**Build → Pipelines → Run pipeline** und wählst dort:

| Variable | Werte | Bedeutung |
|---|---|---|
| `CLUSTER` | `dev`, `test`, `schulung`, `prod` | Welcher Cluster (Datei `clusters/<name>.yml`) |
| `PIPELINE_ACTION` | `install`, `scale`, `upgrade`, `storage`, `operators`, `destroy` | Was gemacht wird |
| `UPGRADE_TYPE` | `patch`, `minor` | nur für `upgrade` |
| `UPGRADE_VERSION` | z. B. `4.18.20` | nur für `upgrade`, leer = neueste verfügbare Version |
| `UPGRADE_ACK` | `false`, `true` | nur für `upgrade minor`: Admin-Acks bestätigen |
| `CONFIRM_DESTROY` | Name des Clusters | nur für `destroy` |

Jede Aktion hat einen **Prüfjob**, der automatisch läuft und zeigt, was
passieren würde, und einen **Ausführungsjob**, den du nach Durchsicht mit ▶
startest:

| `PIPELINE_ACTION` | Prüfjob (automatisch) | Ausführung (manuell ▶) | Danach |
|---|---|---|---|
| `install` | `prepare` (Ignition), `plan` (terraform plan) | `install` (bis 3 h) | `storage` (Infra, Storage), `operators` (Operatoren, GitOps) |
| `scale` | `scale-plan`: welche Knoten dazukommen/wegfallen, terraform plan | `scale` (bis 2 h) | |
| `upgrade` | `upgrade-check`: Gesundheit, Zielversion, Admin-Acks | `upgrade` (bis 5 h) | |
| `storage` | | `storage` läuft direkt | |
| `operators` | | `operators` läuft direkt | |
| `destroy` | | `destroy` | |

Jeder Cluster hat einen eigenen Terraform-State (`<cluster>`), eine eigene
GitLab-Umgebung (`ocp/<cluster>`) und eine eigene Sperre, sodass nie zwei
Jobs gleichzeitig am selben Cluster arbeiten. `scale`, `upgrade`,
`storage` und `operators` holen die kubeconfig des Clusters aus Vault
(`secret/openshift/<cluster>/credentials`, wird von `install` geschrieben).

**Wichtig:** `install` muss innerhalb von 23 Stunden nach `prepare` gestartet
werden, sonst sind die Ignition-Zertifikate abgelaufen und der Job bricht ab.
Dann einfach eine neue Pipeline starten.

### Einrichtung Schritt für Schritt

**1. Repository nach GitLab bringen**

```bash
cd ~/Documents/openshift-installer
git remote add gitlab git@gitlab.example.com:<gruppe>/openshift-installer.git
git push gitlab main
```

**2. Runner bereitstellen**

Einen GitLab Runner (Docker- oder Kubernetes-Executor) registrieren und mit
dem Tag **`ocp-vsphere`** versehen. Der Runner muss erreichen können:

| Ziel | Port | Wofür |
|---|---|---|
| vCenter | 443 | Terraform (VMs), Abfragen |
| DNS-Server des Clusters | 53 | DNS-Prüfung, Auflösung von `api`/`*.apps` |
| Load Balancer / `api.<cluster>.<domain>` | 6443 | `wait-for`, CSR-Freigabe, Storage (`oc`) |
| Webserver der Bootstrap-Ignition | 8080 | Prüfung der `bootstrap.ign`-URL |
| Helper-VM (optional) | 22 | Ansible per SSH |
| `mirror.openshift.com` | 443 | openshift-install und oc herunterladen |
| GitLab (API, Registry) | 443 | Terraform-State, Werkzeug-Image |
| `releases.hashicorp.com`, `registry.access.redhat.com`, `pypi.org`, `galaxy.ansible.com` | 443 | nur beim Bauen des Werkzeug-Images |

Am einfachsten ist ein Runner auf einer VM im gleichen Netz wie der Cluster.
Ein Proxy wird über die Variablen `HTTPS_PROXY`/`NO_PROXY` gesetzt
(`NO_PROXY` muss vCenter, Cluster-Domain und Knotennetz enthalten).

**3. Job-Timeout erhöhen**

*Settings → CI/CD → General pipelines → Timeout* auf mindestens **5h**
setzen. `install` braucht bis zu 90 Minuten, ein Minor-`upgrade` je nach
Knotenzahl mehrere Stunden. Das Projekt-Timeout begrenzt das Job-Timeout.

**4. Vault anbinden und CI/CD-Variablen anlegen**

In Vault die JWT-Anmeldung für GitLab, Policies und je Cluster eine Rolle
`ocp-<cluster>` einrichten: siehe [docs/vault.md](docs/vault.md). Jeder Job
bekommt automatisch ein JWT (`id_tokens` in `.gitlab-ci.yml`), mit dem er
sich anmeldet. Die Rolle ist an Projekt, Branch `main` und die Umgebung
`ocp/<cluster>` gebunden: ein Job für `dev` kommt nicht an die Secrets von
`prod`.

In GitLab unter *Settings → CI/CD → Variables* sind dann nur noch nötig:

| Variable | Typ | Inhalt |
|---|---|---|
| `VAULT_ADDR` | Variable | z. B. `https://vault.example.local:8200` |
| `VAULT_CACERT` | **File** | nur wenn Vault ein Zertifikat einer eigenen CA hat |
| `HELPER_SSH_KNOWN_HOSTS` | **File** | nur mit Helper-VM: Ausgabe von `ssh-keyscan <helper>` |

Ohne HashiCorp Vault (`OCP_SECRETS_BACKEND=local` als CI-Variable) kommen
die Secrets wie früher aus CI-Variablen: `VSPHERE_PASSWORD`,
`OCP_PULL_SECRET` (File), `OCP_SSH_PUBLIC_KEY` (File),
`HELPER_SSH_PRIVATE_KEY` (File) und `OCP_KUBECONFIG` (File, Scope
`ocp/<cluster>`), alle *Protected*.

**5. Schutz für prod**

Für `prod` unter *Operate → Environments → Protected environments* die
Umgebung `ocp/prod` schützen und Freigaben (Approvals) verlangen. Dann
startet `install` oder `destroy` für prod nur nach Freigabe. Zusätzlich
kann die Vault-Rolle `ocp-prod` auf bestimmte Benutzer (`user_login`)
beschränkt werden.

**6. Pipeline starten**

Der erste Push auf `main` baut das Werkzeug-Image (einige Minuten) und
prüft den Code. Danach *Run pipeline* mit `CLUSTER=dev` und
`PIPELINE_ACTION=install` starten, den Plan im Log von `plan` prüfen und
beim Job `install` auf ▶ klicken.

**7. Zugangsdaten**

Nach der Installation schreibt der Job kubeconfig, kubeadmin-Passwort und
Konsolen-URL nach `secret/openshift/<cluster>/credentials` in Vault:

```bash
vault kv get -field=kubeadmin_password secret/openshift/dev/credentials
vault kv get -field=kubeconfig secret/openshift/dev/credentials > kubeconfig-dev
```

Zusätzlich liegen sie 30 Tage in den Artefakten des `install`-Jobs (nur für
Developer+).

### Terraform-State

Die Pipeline setzt `TF_HTTP_ADDRESS` usw. auf
`<gitlab>/api/v4/projects/<id>/terraform/state/<cluster>`. Ansible legt dann
automatisch `terraform/backend_generated.tf` an. Der State ist unter
*Operate → Terraform states* sichtbar und gesperrt, solange ein Job läuft.

Lokal (ohne `TF_HTTP_ADDRESS`) liegt der State je Cluster in
`install/state/<cluster>/terraform.tfstate`.
Lokal und Pipeline nicht gemischt für denselben Cluster verwenden. Um einen
lokal installierten Cluster in die Pipeline zu übernehmen, den lokalen State
einmalig hochladen:

```bash
cd terraform
export TF_HTTP_ADDRESS="https://gitlab.example.com/api/v4/projects/<id>/terraform/state/dev"
export TF_HTTP_LOCK_ADDRESS="$TF_HTTP_ADDRESS/lock" TF_HTTP_UNLOCK_ADDRESS="$TF_HTTP_ADDRESS/lock"
export TF_HTTP_LOCK_METHOD=POST TF_HTTP_UNLOCK_METHOD=DELETE
export TF_HTTP_USERNAME=<gitlab-benutzer> TF_HTTP_PASSWORD=<personal-access-token>
printf 'terraform {\n  backend "http" {}\n}\n' > backend_generated.tf
terraform init -migrate-state   # fragt nach dem alten State: install/state/dev/terraform.tfstate
```

### Werkzeug-Image

`ci/Containerfile` baut auf UBI 9 auf und enthält Terraform mit vorab
geladenem vSphere-Provider, ansible-core, die Collections aus
`ansible/requirements.yml` sowie ansible-lint. Gebaut wird mit Buildah ohne
Docker-Daemon. Funktioniert das auf dem Runner nicht (z. B. fehlende
Berechtigungen), das Image einmal von Hand bauen und pushen:

```bash
podman build -f ci/Containerfile -t registry.gitlab.example.com/<gruppe>/openshift-installer/ocp-tools:latest .
podman push registry.gitlab.example.com/<gruppe>/openshift-installer/ocp-tools:latest
```

Ein anderes Image lässt sich über die Variable `TOOLS_IMAGE` setzen.
`openshift-install` und `oc` sind nicht im Image, sondern werden je nach
`ocp_release` geladen und im Pipeline-Cache gehalten.

## Knoten hinzufügen oder entfernen

1. In `clusters/<cluster>.yml` unter `infra.nodes` bzw. `worker.nodes` eine
   Zeile mit Name und IP ergänzen (neuer Knoten) oder löschen (Knoten
   entfernen). Für neue Knoten DNS-Einträge anlegen, dann committen.
2. Prüfen, was passiert:
   - GitLab: *Run pipeline* mit `PIPELINE_ACTION=scale`, Log von `scale-plan` lesen
   - lokal: `ansible-playbook scale.yml -e cluster=dev -e scale_mode=plan`
3. Ausführen: Job `scale` starten bzw. `ansible-playbook scale.yml -e cluster=dev`

Was dabei passiert:

- **Neue Knoten:** aktuelle Worker-Ignition aus dem Cluster holen, VMs per
  Terraform anlegen, CSRs freigeben, bis die Knoten `Ready` sind. Neue
  Infra-Knoten bekommen Label und Taint, die Router-Anzahl wird angepasst.
- **Wegfallende Knoten:** `cordon`, `drain` (Pods werden verschoben),
  `oc delete node`, danach löscht Terraform die VM.
- Der Load Balancer (Helper) bekommt die neue Knotenliste.

Hinweise:

- Entfernt wird genau der Knoten, dessen Zeile gelöscht wurde (z. B. nur
  `worker-1`). Die übrigen Knoten bleiben unverändert.
- Die IP eines bestehenden Knotens nicht ändern: Terraform würde die VM
  neu anlegen. Stattdessen Knoten entfernen und mit neuem Namen anlegen.
- Master werden nie hinzugefügt oder entfernt (immer 3).
- Alle Infra-Knoten auf einmal entfernen wird abgelehnt, weil Router,
  Registry und Monitoring an sie gebunden sind.
- Änderst du `cpus`/`memory_mb` bestehender Knoten, zeigt der Plan das an.
  Terraform fährt die VMs dafür ggf. herunter. Solche Änderungen besser
  einzeln und außerhalb der Geschäftszeit ausführen.

## Cluster-Update (Patch und Minor)

| Art | Beispiel | Wie |
|---|---|---|
| **Patch** | 4.18.12 → 4.18.20 | im gleichen Kanal auf die neueste (oder angegebene) Version |
| **Minor** | 4.18 → 4.19 | Kanal auf `stable-4.19` umstellen, Admin-Acks setzen, Update |
| **Major** | 4 → 5 | gibt es bei OpenShift nicht als In-Place-Update. Dafür wird ein neuer Cluster gebaut und die Anwendungen werden migriert. |

Ablauf:

1. GitLab: *Run pipeline* mit `PIPELINE_ACTION=upgrade`, `UPGRADE_TYPE`
   (`patch` oder `minor`), optional `UPGRADE_VERSION`.
   Lokal: `ansible-playbook upgrade.yml -e cluster=dev -e upgrade_type=patch -e upgrade_mode=check`
2. `upgrade-check` prüft und zeigt:
   - alle Cluster-Operatoren `Available` und nicht `Degraded`
   - alle MachineConfigPools aktualisiert, kein laufendes Update
   - aktuelle Version, Kanal und Zielversion
   - bei Minor: nötige **Admin-Acks** (z. B. für entfernte Kubernetes-APIs)
3. `upgrade` (manuell ▶) legt zuerst ein **etcd-Backup** auf dem ersten
   Master an (`/home/core/assets/backup`), startet das Update und wartet,
   bis Control Plane und alle Knoten fertig sind.

Bei einem Minor-Update mit Admin-Acks bricht die Prüfung ab, bis du die
Release Notes gelesen hast und `UPGRADE_ACK=true` setzt. Vor einem
Minor-Update zuerst per Patch-Update auf den neuesten Stand der aktuellen
Version gehen.

Nach dem Update in `clusters/<cluster>.yml` `ocp_release` auf die neue
Version setzen. Nach einem Minor-Update auch `vsphere_rhcos_template` auf ein
passendes RHCOS-Template, damit neue Knoten (scale) damit starten.

## Variablen

Jede Variable kann in `ansible/inventory/group_vars/all/main.yml` (für alle
Cluster) oder in `clusters/<name>.yml` (nur für diesen Cluster, hat Vorrang)
stehen. Typischerweise je Cluster gesetzt: Identität, DNS, Netz, Knoten,
Version, Template, vSphere-Ziel, Load Balancer, Storage-Größen.

### OpenShift

| Variable | Standard | Beschreibung |
|---|---|---|
| `ocp_release` | `stable-4.18` | Version von `openshift-install`/`oc`. Muss zum RHCOS-Template passen. Für reproduzierbare Installationen feste Version angeben, z. B. `4.18.12`. |
| `cluster` | aus `CLUSTER` | Gewählte Cluster-Datei (`-e cluster=dev`) |
| `ocp_cluster_name` | Cluster-Datei | Clustername, Teil aller DNS-Namen |
| `ocp_base_domain` | Cluster-Datei | Basis-Domain |
| `ocp_network_type` | `OVNKubernetes` | CNI |
| `ocp_cluster_network_cidr` | `10.128.0.0/14` | Pod-Netz |
| `ocp_cluster_network_host_prefix` | `23` | Pod-Subnetz je Knoten |
| `ocp_service_network_cidr` | `172.30.0.0/16` | Service-Netz |
| `ocp_machine_network_cidr` | Cluster-Datei | Netz der VMs |
| `ocp_ssh_public_key_file` | `~/.ssh/id_ed25519.pub` | SSH-Key für Benutzer `core` |
| `ocp_pull_secret_file` | leer | Pfad zum Pull-Secret; alternativ `vault_ocp_pull_secret` |
| `ocp_regenerate_ignition` | `false` | Ignition neu erzeugen, auch wenn vorhanden |

### vSphere

| Variable | Beschreibung |
|---|---|
| `vsphere_server` | vCenter FQDN |
| `vsphere_user` | Benutzer; das Passwort kommt aus Vault (`vsphere_password`) |
| `vsphere_allow_unverified_ssl` | selbstsignierte Zertifikate akzeptieren |
| `vsphere_datacenter`, `vsphere_cluster` | Datacenter und Compute-Cluster |
| `vsphere_resource_pool` | leer = Root-Pool des Clusters |
| `vsphere_datastore` | Datastore für VM-Disks **und** CSI-Volumes |
| `vsphere_network` | Portgruppe |
| `vsphere_folder`, `vsphere_create_folder` | VM-Ordner (relativ zum Datacenter) und ob er angelegt wird |
| `vsphere_rhcos_template` | Name des RHCOS-Templates |

### Knoten und Netz

| Variable | Beschreibung |
|---|---|
| `ocp_node_layout` | `bootstrap: { ip }`; je Rolle `master`, `infra`, `worker`: `size` (`cpus`, `memory_mb`, `disk_gb`) und `nodes` (Name → `{ ip, optional eigene Größe }`). Master immer 3; Infra und Worker beliebig (beide leer = Compact Cluster). Das alte Format mit `count`/`ip_start` wird weiter verstanden. |
| `ocp_nodes` | Wird aus `ocp_node_layout` erzeugt. Kann stattdessen direkt als Map `name: {role, ip, ...}` gesetzt werden. |
| `ocp_role_defaults` | Standardgrößen je Rolle, wenn im Layout nichts angegeben ist |
| `ocp_node_gateway`, `ocp_node_netmask`, `ocp_node_dns_servers`, `ocp_node_interface` | Statische IP-Konfiguration (Interface bei VMXNET3 meist `ens192`) |
| `ocp_bootstrap_ignition_url` | HTTP-URL, unter der `bootstrap.ign` erreichbar ist |

### Infra-Knoten

Gibt es Knoten mit Rolle `infra`, werden sie nach der Installation
umgestellt: eigener MachineConfigPool `infra`, Label
`node-role.kubernetes.io/infra`, optional Taint `infra=reserved` und
Verlagerung von Router, Image Registry und Monitoring dorthin.

| Variable | Standard | Beschreibung |
|---|---|---|
| `ocp_infra_taint` | `true` | Taint `node-role.kubernetes.io/infra=reserved` (NoSchedule, NoExecute): nur Infra-Dienste laufen dort |
| `ocp_infra_remove_worker_label` | `true` | Worker-Label entfernen; die Knoten gehören dann nur zum Pool `infra` |
| `ocp_infra_move_router` | `true` | IngressController `default` auf Infra (Replicas = Anzahl Infra-Knoten, max. 3) |
| `ocp_infra_move_registry` | `true` | Image Registry auf Infra |
| `ocp_infra_move_monitoring` | `true` | Prometheus, Alertmanager, Thanos usw. auf Infra. **Ersetzt** eine vorhandene `cluster-monitoring-config`. |

### Storage

| Variable | Standard | Beschreibung |
|---|---|---|
| `ocp_default_storage_class` | `thin-csi` | Wird als Default-StorageClass markiert, alle anderen verlieren die Markierung |
| `ocp_extra_storage_classes` | `[]` | Weitere StorageClasses mit vSphere Storage Policy (`name`, `storage_policy`, `fstype`, `reclaim_policy`) |
| `ocp_registry_storage_enabled` | `true` | Image Registry auf `Managed` mit PVC (RWO, 1 Replica, Recreate) |
| `ocp_registry_storage_size` | `100Gi` | Größe des Registry-PVC |
| `ocp_storage_smoke_test` | `true` | Test-PVC mit Pod anlegen, auf `Bound` warten, wieder löschen |

### Operatoren und GitOps

Alle Einstellungen: [docs/gitops.md](docs/gitops.md)

| Variable | Standard | Beschreibung |
|---|---|---|
| `ocp_operators` | `[openshift-gitops-operator]` | Operatoren, die nach dem Storage installiert werden |
| `ocp_gitops_source` | `auto` | `repo` = ein GitOps-Repository, `group` = alle Repositories einer GitLab-Gruppe |
| `vault_gitlab_path`, `ocp_gitlab_vault_keys` | leer, `gitlab_*` | wo die GitLab-Angaben in Vault stehen |

### Secrets und Zertifikate

| Variable | Standard | Beschreibung |
|---|---|---|
| `ocp_secrets_backend` | `hashicorp_vault` | `local` = Ansible-Vault/CI-Variablen statt HashiCorp Vault (auch über `OCP_SECRETS_BACKEND`) |
| `vault_kv_mount` | `secret` | KV-v2-Mount |
| `vault_common_path` | `openshift/common` | Secrets für alle Cluster |
| `vault_cluster_path` | `openshift/<cluster>` | Secrets je Cluster (haben Vorrang) |
| `vault_credentials_path` | `openshift/<cluster>/credentials` | Ziel für kubeconfig und kubeadmin-Passwort |
| `vault_auth_method` | `jwt` in GitLab, sonst `token` | Anmeldung an Vault |
| `vault_jwt_mount`, `vault_jwt_role` | `jwt`, `ocp-<cluster>` | JWT-Mount und Rolle |
| `vault_store_credentials` | `true` | Zugangsdaten nach der Installation in Vault schreiben |
| `ocp_ingress_cert_source` | `none` | `kv` = Zertifikat aus Vault-KV, `pki` = von der Vault-PKI ausstellen lassen |
| `vault_pki_mount`, `vault_pki_role`, `vault_pki_ttl` | `pki`, `openshift-ingress`, `8760h` | PKI-Einstellungen |

### Helper (optional)

| Variable | Standard | Beschreibung |
|---|---|---|
| `helper_hosts` | `[]` | Helper-VMs dieses Clusters (in der Cluster-Datei) |
| `helper_http_port` | `8080` | Port des Ignition-Webservers |
| `helper_webroot` | `/var/www/html/ignition` | Ablage von `bootstrap.ign` |

## Wie die Teile zusammenspielen

**Ignition über guestinfo.** Jede VM bekommt in `extra_config`:

- `guestinfo.ignition.config.data` (Base64 der Ignition-Datei)
- `guestinfo.ignition.config.data.encoding = base64`
- `guestinfo.afterburn.initrd.network-kargs = ip=<ip>::<gw>:<mask>:<fqdn>:ens192:none nameserver=<dns>`

Master und Worker bekommen `master.ign` bzw. `worker.ign` direkt. Der Bootstrap
bekommt `append-bootstrap.ign`, die `bootstrap.ign` per HTTP nachlädt.

**Bootstrap entfernen.** Terraform hat die Variable `bootstrap_enabled`. Ansible
setzt sie nach `bootstrap-complete` auf `false`; der nächste `apply` löscht
nur die Bootstrap-VM.

**Storage.** Weil `install-config.yaml` die vCenter-Zugangsdaten enthält,
installiert OpenShift den vSphere-CSI-Treiber selbst und legt die
StorageClass `thin-csi` an. Die Rolle `storage` wartet auf den Treiber,
setzt die Default-StorageClass, legt optionale Policy-basierte StorageClasses
an, stellt die Image Registry auf ein PVC um und prüft mit einem Test-Pod.

**Terraform allein nutzen.** `terraform/terraform.tfvars.example` nach
`terraform.tfvars` kopieren, `TF_VAR_vsphere_password` setzen, Ignition-Dateien
in `ignition_dir` bereitstellen, dann `terraform init && terraform apply`.

## Einzelne Phasen

```bash
# immer mit -e cluster=<name>
ansible-playbook site.yml -e cluster=dev --tags prereq      # nur prüfen
ansible-playbook site.yml -e cluster=dev --tags ignition    # install-config + Ignition
ansible-playbook site.yml -e cluster=dev --tags vms         # nur VMs anlegen
ansible-playbook site.yml -e cluster=dev --tags bootstrap   # warten, Bootstrap entfernen
ansible-playbook site.yml -e cluster=dev --tags csr         # CSRs freigeben
ansible-playbook site.yml -e cluster=dev --tags certs       # Ingress-Zertifikat aus Vault einspielen
ansible-playbook site.yml -e cluster=dev --tags infra       # Infra-Knoten einrichten
ansible-playbook site.yml -e cluster=dev --tags storage     # Storage erneut anwenden
ansible-playbook site.yml -e cluster=dev --tags operators,gitops  # Operatoren, Argo CD mit GitLab
ansible-playbook plan.yml -e cluster=dev                    # terraform plan anzeigen
ansible-playbook scale.yml -e cluster=dev -e scale_mode=plan  # Knotenänderung prüfen
ansible-playbook scale.yml -e cluster=dev                   # Knoten hinzufügen/entfernen
ansible-playbook upgrade.yml -e cluster=dev -e upgrade_type=patch -e upgrade_mode=check
ansible-playbook upgrade.yml -e cluster=dev -e upgrade_type=minor -e upgrade_ack=true
ansible-playbook destroy.yml -e cluster=dev                 # alle VMs löschen
```

## Wichtige Hinweise

- **24-Stunden-Grenze:** Die Zertifikate in den Ignition-Dateien laufen nach
  24 Stunden ab. Wenn die VMs nicht innerhalb dieser Zeit installiert werden,
  `ocp_regenerate_ignition: true` setzen, VMs löschen und neu starten.
- **Template-Version:** RHCOS im Template sollte zur OpenShift-Version passen
  (gleiche Minor-Version). Die Knoten aktualisieren sich danach selbst.
- **Terraform-State** liegt lokal in `terraform/terraform.tfstate`. Für Teams
  einen Remote-Backend (z. B. S3, Consul, GitLab) in `versions.tf` ergänzen.
- **Erneut ausführen** ist möglich: vorhandene Ignition wird nicht überschrieben,
  Terraform ändert nur Abweichungen, `ignore_changes` schützt laufende VMs vor
  Neuanlage durch geänderte Ignition.
- Nicht abgedeckt: Disconnected/Air-Gap-Installation, mehrere Failure Domains,
  DHCP-Varianten, Infra-Knoten.

## Fehlersuche

```bash
# Bootstrap-Logs sammeln
../install/bin/openshift-install gather bootstrap --dir ../install/ocp \
  --bootstrap 10.10.100.20 --master 10.10.100.21

# Auf einem Knoten
ssh core@master-0.ocp.example.local journalctl -b -f -u kubelet -u crio

# Offene CSRs
oc get csr | grep Pending
```
