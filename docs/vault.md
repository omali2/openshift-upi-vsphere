# HashiCorp Vault: Secrets und Zertifikate

Die Playbooks holen alle Geheimnisse aus HashiCorp Vault (KV v2) und
optional Zertifikate aus der Vault-PKI. Nach der Installation schreiben sie
kubeconfig und kubeadmin-Passwort zurück nach Vault.

## Pfade und Schlüssel

| Pfad (KV v2, Mount `secret`) | Wer | Inhalt |
|---|---|---|
| `secret/openshift/common` | lesen | Werte für alle Cluster |
| `secret/openshift/<cluster>` | lesen | Werte je Cluster, überschreiben `common` |
| `secret/openshift/<cluster>/credentials` | lesen + schreiben | `kubeconfig`, `kubeadmin_password`, `console_url` (schreibt `install`) |

Schlüssel in `common` bzw. `<cluster>`:

| Schlüssel | Pflicht | Inhalt |
|---|---|---|
| `vsphere_password` | ja | Passwort des vCenter-Benutzers (`vsphere_user`) |
| `pull_secret` | ja | Red-Hat-Pull-Secret (JSON) |
| `ssh_public_key` | ja | öffentlicher SSH-Schlüssel für den Benutzer `core` |
| `helper_ssh_private_key` | mit Helper-VM | privater SSH-Schlüssel, mit dem Ansible die Helper-VM erreicht |
| `vsphere_ca_cert` | empfohlen | Root-CA des vCenter (PEM). Terraform vertraut ihr, und sie kommt als `additionalTrustBundle` in den Cluster |
| `additional_trust_bundle` | optional | weitere Firmen-CAs (PEM), ebenfalls in `additionalTrustBundle` |
| `ingress_cert`, `ingress_key`, `ingress_ca` | bei `ocp_ingress_cert_source: kv` | Wildcard-Zertifikat `*.apps.<cluster>.<domain>`, Schlüssel und ausstellende CA (PEM) |
| `gitlab_*` | für GitOps | GitLab-Adresse, Token und Pull-Secret, siehe [gitops.md](gitops.md) |

Mit `ocp_ingress_cert_source: pki` stellt die Vault-PKI (`pki/issue/openshift-ingress`)
das Wildcard-Zertifikat bei jedem Lauf der Phase `certs` neu aus.

## Secrets anlegen

```bash
export VAULT_ADDR=https://vault.example.local:8200
vault login -method=oidc

vault secrets enable -path=secret kv-v2          # falls noch nicht vorhanden

vault kv put secret/openshift/common \
  pull_secret=@pull-secret.json \
  ssh_public_key=@id_ed25519.pub \
  vsphere_ca_cert=@vcenter-ca.pem \
  helper_ssh_private_key=@helper_id_ed25519

vault kv put secret/openshift/dev      vsphere_password='...'
vault kv put secret/openshift/test     vsphere_password='...'
vault kv put secret/openshift/schulung vsphere_password='...'
vault kv put secret/openshift/prod     vsphere_password='...' \
  ingress_cert=@apps-prod.crt ingress_key=@apps-prod.key ingress_ca=@firmen-ca.pem
```

Für prod in `clusters/prod.yml` dann `ocp_ingress_cert_source: kv` setzen.

## Policies (eine je Cluster)

```hcl
# ocp-dev.hcl  (für test, schulung, prod entsprechend)
path "secret/data/openshift/common"            { capabilities = ["read"] }
path "secret/data/openshift/dev"               { capabilities = ["read"] }
path "secret/data/openshift/dev/credentials"   { capabilities = ["create", "read", "update"] }
path "pki/issue/openshift-ingress"             { capabilities = ["update"] }   # nur bei PKI
```

```bash
for c in dev test schulung prod; do
  sed "s/dev/$c/g" ocp-dev.hcl | vault policy write "ocp-$c" -
done
```

## Anmeldung aus GitLab (JWT)

Jeder Pipeline-Job bekommt ein JWT (`id_tokens: VAULT_ID_TOKEN` mit
`aud: $VAULT_ADDR`) und meldet sich damit bei der Rolle `ocp-<cluster>` an.

```bash
vault auth enable jwt
vault write auth/jwt/config \
  oidc_discovery_url="https://gitlab.example.com" \
  bound_issuer="https://gitlab.example.com"
```

Rolle je Cluster, gebunden an Projekt, geschützten Branch `main` und die
GitLab-Umgebung des Clusters (`<id>` = GitLab-Projekt-ID):

```bash
for c in dev test schulung prod; do
cat > role.json <<JSON
{
  "role_type": "jwt",
  "user_claim": "user_login",
  "bound_audiences": ["https://vault.example.local:8200"],
  "bound_claims_type": "glob",
  "bound_claims": {
    "project_id": "<id>",
    "ref": "main",
    "ref_type": "branch",
    "ref_protected": "true",
    "environment": "ocp/$c"
  },
  "token_policies": ["ocp-$c"],
  "token_ttl": "1h"
}
JSON
vault write "auth/jwt/role/ocp-$c" @role.json
done
```

`bound_audiences` muss genau dem Wert von `VAULT_ADDR` in GitLab entsprechen.
Die Playbooks melden sich bei jedem Vault-Zugriff neu an, daher reicht eine
kurze `token_ttl`.

Für prod kann man zusätzlich `"user_login": "saeid"` (oder eine Liste) in
`bound_claims` aufnehmen, damit nur bestimmte Personen prod-Jobs starten.

In GitLab nur noch `VAULT_ADDR` (und bei eigener CA `VAULT_CACERT` als
Datei-Variable) setzen.

## Anmeldung lokal (Mac/Linux)

```bash
pip3 install hvac
export VAULT_ADDR=https://vault.example.local:8200
vault login -method=oidc        # legt ~/.vault-token an
ansible-playbook site.yml -e cluster=dev
```

Die Playbooks nutzen `VAULT_TOKEN` bzw. `~/.vault-token`. Der Benutzer
braucht die gleichen Policies wie die Pipeline-Rolle.

## Hinweise

- Auf macOS beachtet Terraform `SSL_CERT_FILE` nicht. Die vCenter-CA dort
  einmal in den Schlüsselbund aufnehmen
  (`sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain vcenter-ca.pem`)
  oder `vsphere_allow_unverified_ssl: true` setzen.
- Schlüsseldateien (Helper-SSH-Schlüssel, CA-Bundle) legen die Playbooks unter
  `install/.secrets/<cluster>/` ab (Rechte 0600/0700, in `.gitignore`).
  Der private Schlüssel des Ingress-Zertifikats wird nach dem Einspielen gelöscht.
- Ohne Vault: `OCP_SECRETS_BACKEND=local` (Umgebungsvariable oder
  CI-Variable). Dann gelten wieder `vault.yml` bzw. die CI-Variablen
  `VSPHERE_PASSWORD`, `OCP_PULL_SECRET`, `OCP_SSH_PUBLIC_KEY`,
  `HELPER_SSH_PRIVATE_KEY`, `OCP_KUBECONFIG`.
