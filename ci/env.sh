#!/usr/bin/env bash
# Wird in jedem Pipeline-Job per "source ci/env.sh" geladen.

# Zugang zum GitLab-managed Terraform State
export TF_HTTP_PASSWORD="${CI_JOB_TOKEN:-}"

# SSH für die optionale Helper-VM (Datei-Variablen in GitLab)
mkdir -p ~/.ssh && chmod 700 ~/.ssh
if [ -n "${HELPER_SSH_KNOWN_HOSTS:-}" ]; then
  cp "$HELPER_SSH_KNOWN_HOSTS" ~/.ssh/known_hosts
  chmod 600 ~/.ssh/known_hosts
fi
if [ -n "${HELPER_SSH_PRIVATE_KEY:-}" ]; then
  eval "$(ssh-agent -s)" >/dev/null
  chmod 600 "$HELPER_SSH_PRIVATE_KEY"
  ssh-add -q "$HELPER_SSH_PRIVATE_KEY"
fi

# Vorhandene kubeconfig für Folgeläufe (z. B. nur Storage) bereitstellen
if [ -n "${OCP_KUBECONFIG:-}" ] && [ ! -f "install/${CLUSTER}/auth/kubeconfig" ]; then
  mkdir -p "install/${CLUSTER}/auth"
  cp "$OCP_KUBECONFIG" "install/${CLUSTER}/auth/kubeconfig"
fi
