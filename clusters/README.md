# Cluster-Definitionen

Eine Datei je Cluster. Der Dateiname ist die Cluster-ID für Ansible
(`-e cluster=<name>`) und GitLab (`CLUSTER=<name>`).

Neuen Cluster anlegen:

```bash
cp clusters/beispiel.yml.example clusters/neu.yml
vi clusters/neu.yml
```

`beispiel.yml.example` ist ausführlich kommentiert und zeigt IP-Plan,
DNS-Einträge (`api`, `api-int`, `*.apps`, Knoten) und Load-Balancer-Ports. Alle
Werte darin sind Beispielwerte.

Danach in `.gitlab-ci.yml` den Namen bei `CLUSTER.options` ergänzen.

Alle Werte, die hier fehlen, kommen aus
`ansible/inventory/group_vars/all/main.yml`.

IP-Adressen werden je Knoten fest eingetragen (`ocp_node_layout.<rolle>.nodes`,
Name → `{ ip: ... }`). Beispiel und Regeln: README, Abschnitt Schritt 5.
