# Operatoren und GitOps

Nach dem Storage installiert der Ablauf Operatoren und verbindet Argo CD mit GitLab.
Danach sucht Argo CD selbst alle 3 Minuten in GitLab und rollt Anwendungen aus.

```
Vault ──> Ansible ──> OpenShift GitOps (Argo CD) ──> ApplicationSet
                                                         │ fragt GitLab ab
                                          je Anwendung eine Argo-CD-Application
                                                         │
                                          Namespace mit dem Namen der Anwendung
```

## 1. Operatoren wählen

Standard ist nur `openshift-gitops-operator`. Weitere je Cluster in `clusters/<name>.yml`
(die Liste ersetzt den Standard, GitOps also mit angeben):

```yaml
ocp_operators:
  - openshift-gitops-operator          # Argo CD
  - openshift-pipelines-operator-rh    # Tekton-Pipelines
  - openshift-cert-manager-operator    # Zertifikate automatisch ausstellen
  - web-terminal                       # Terminal in der Weboberfläche
```

Jeder andere Operator aus dem OperatorHub geht auch, mit seinem Paketnamen
(`oc get packagemanifests`). Braucht er einen eigenen Namespace, Channel oder Katalog:

```yaml
ocp_operator_catalog_extra:
  mein-operator: { namespace: mein-namespace, channel: stable, source: certified-operators, scope: own }
```

`scope: own` heißt, der Operator arbeitet nur in seinem Namespace, `all` (Standard) im
ganzen Cluster. Wird ein Operator aus der Liste gestrichen, bleibt er im Cluster und muss
dort von Hand entfernt werden.

## 2. GitLab-Angaben in Vault

Gelesen wird aus `secret/openshift/common` und `secret/openshift/<cluster>` (hat Vorrang).

| Feld | Nötig | Inhalt |
|---|---|---|
| `gitlab_url` | bei `group` | `https://gitlab.example.com` |
| `gitlab_repo_url` | bei `repo` | HTTPS-Adresse des GitOps-Repositorys, endet meist auf `.git` |
| `gitlab_group` | bei `group` | Pfad oder ID der Gruppe, z. B. `team/anwendungen` |
| `gitlab_token` | ja | Zugriffstoken für GitLab, siehe unten |
| `gitlab_username` | bei Deploy-Token | Benutzername des Tokens, sonst beliebig (Standard `argocd`) |
| `gitlab_pull_secret` | für private Images | Docker-Config-JSON für die GitLab-Registry |
| `gitlab_ca_cert` | optional | CA von GitLab (PEM). Fehlt das Feld, gilt `additional_trust_bundle`. Leer setzen, wenn GitLab ein öffentliches Zertifikat hat |

```bash
vault kv patch secret/openshift/common \
  gitlab_url=https://gitlab.example.com \
  gitlab_group=team/anwendungen \
  gitlab_token='glpat-...' \
  gitlab_pull_secret=@gitlab-registry.json
```

**Stehen die Angaben schon woanders?** Pfad und Feldnamen in
`ansible/inventory/group_vars/all/main.yml` eintragen, in Vault ändert sich nichts:

```yaml
vault_gitlab_path: openshift/gitlab      # eigener Pfad im Mount "secret"
ocp_gitlab_vault_keys:
  url: gitlab_url                        # rechts der Feldname in Vault
  token: mein_feldname
  # ... die übrigen Zeilen stehen lassen
```

Die Vault-Policy jedes Clusters braucht dann auch Leserecht auf diesen Pfad:
`path "secret/data/openshift/gitlab" { capabilities = ["read"] }`

**Zwei verschiedene Zugänge:** `gitlab_token` liest den Code, `gitlab_pull_secret` lädt
Container-Images.

- Token bei `group`: Gruppen-Token mit `read_api` und `read_repository`, Rolle mindestens
  Reporter. Bei `repo` reicht ein Projekt- oder Deploy-Token mit `read_repository`.
- Pull-Secret: Deploy-Token mit `read_registry`, Form
  `{"auths": {"registry.example.com": {"auth": "<base64 von benutzer:token>"}}}`.
  Es wird dem Pull-Secret des Clusters hinzugefügt, der Red-Hat-Zugang bleibt erhalten.
  Alle Namespaces können damit Images aus dieser Registry laden.

Läuft ein Token ab: neues Token in Vault eintragen und die Aktion `operators` starten.

## 3. Anwendungen in GitLab ablegen

Steht `gitlab_repo_url` in Vault, gilt Variante A, sonst Variante B. Fest wählen:
`ocp_gitops_source: repo` oder `group`.

**A: ein GitOps-Repository (`repo`).** Jeder Ordner unter `clusters/<cluster>/` ist eine Anwendung:

```
gitops.git
└── clusters/
    ├── dev/
    │   ├── shop/        deployment.yaml, service.yaml ...
    │   └── portal/      kustomization.yaml
    └── prod/
        └── shop/
```

**B: eine GitLab-Gruppe (`group`).** Jedes Repository der Gruppe und ihrer Untergruppen, das
den Ordner `deploy/<cluster>` enthält, ist eine Anwendung. Ohne diesen Ordner wird es
übersprungen. Repository-Namen müssen in der Gruppe eindeutig sein.

```
team/anwendungen/shop.git
├── src/ ...
└── deploy/
    ├── dev/       kustomization.yaml, Helm-Chart oder einfache YAML-Dateien
    └── prod/
```

Name und Namespace der Anwendung sind der Ordner- bzw. Repository-Name in Kleinbuchstaben.
Den Namespace legt Argo CD an.

## 4. Starten

- Neuer Cluster: läuft bei `install` automatisch nach `storage`.
- Vorhandener Cluster: Pipeline mit `PIPELINE_ACTION=operators`, oder lokal
  `ansible-playbook site.yml -e cluster=dev --tags tools,operators,gitops`

Am Ende zeigt das Log die Adresse von Argo CD und die gefundenen Anwendungen. Anmeldung mit
„Log in via OpenShift“, `kubeadmin` ist dort Administrator.

## Verhalten und Grenzen

| Variable | Standard | Bedeutung |
|---|---|---|
| `ocp_gitops_enabled` | `true`, wenn GitOps in der Liste steht | `false`: Argo CD ohne GitLab-Anbindung |
| `ocp_gitops_repo_path` | `clusters/<cluster>/*` | Ordner bei `repo` |
| `ocp_gitops_revision` | `HEAD` | Branch oder Tag bei `repo` |
| `ocp_gitops_group_path` | `deploy/<cluster>` | Ordner bei `group` |
| `ocp_gitops_interval` | `180` | Sekunden zwischen zwei Abfragen |
| `ocp_gitops_prune` | `true` | in GitLab gelöschte Objekte auch im Cluster löschen |
| `ocp_gitops_self_heal` | `true` | Änderungen von Hand zurücksetzen |
| `ocp_gitops_delete_removed_apps` | `false` | verschwindet eine ganze Anwendung aus GitLab: `false` lässt sie im Cluster laufen, `true` löscht sie |

Wer in GitLab auf diese Repositories schreiben darf, verändert den Cluster. Deshalb gilt:

- Nur Repositories aus der angegebenen Quelle sind erlaubt.
- System-Namespaces sind gesperrt (`ocp_gitops_denied_namespaces`).
- Anwendungen dürfen außer ihrem Namespace keine clusterweiten Objekte anlegen, z. B. keine
  ClusterRoles oder CRDs. Dafür ein eigenes AppProject anlegen.
- Für prod den Branch in GitLab schützen und Änderungen nur über Merge Requests zulassen.

## Fehlersuche

| Meldung | Ursache und Lösung |
|---|---|
| „GitOps braucht Angaben zu GitLab“ | Feld fehlt in Vault oder heißt anders, siehe Abschnitt 2 |
| `401` oder `authentication required` | Token falsch, abgelaufen oder ohne `read_api`/`read_repository` |
| `404` bei der Gruppe | `gitlab_group` prüfen, das Token muss die Gruppe sehen |
| `x509: certificate signed by unknown authority` | CA von GitLab als `gitlab_ca_cert` in Vault ablegen |
| Keine Anwendungen gefunden | Ordner fehlt, siehe Abschnitt 3 |
| `do not match any of the allowed destinations` | Name ist ein gesperrter Namespace, Anwendung umbenennen |
| `is not permitted in project` | Anwendung enthält clusterweite Objekte |
| `ImagePullBackOff` | `gitlab_pull_secret` fehlt oder passt nicht zur Registry |

```bash
oc -n openshift-gitops get applicationset gitlab-apps -o yaml   # Abschnitt status
oc -n openshift-gitops get applications
oc get subscriptions.operators.coreos.com,csv -A
```

Die Knoten müssen GitLab und die GitLab-Registry über HTTPS erreichen.
