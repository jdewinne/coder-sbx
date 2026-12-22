#!/usr/bin/env bash
# Creates (or replaces) the secret docker-sbx-credentials that the docker-sbx
# workspace pods sign in to Docker with. Run it inside the sandbox. It asks for
# the values, so they stay out of the shell history and the process list.
#   NAMESPACE   namespace of the workspaces (default: coder)
set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="${NAMESPACE:-coder}"
name=docker-sbx-credentials
k() { k0s kubectl -n "$namespace" "$@"; }

read -r -p 'Docker username: ' user
read -r -s -p 'Docker access token: ' token
echo
if [ -z "$user" ] || [ -z "$token" ]; then
  echo "Username and token are both required." >&2
  exit 1
fi

# "replace" rather than "apply", which would copy the values into an annotation.
existing=$(k get secret "$name" --ignore-not-found -o name)
action=create
[ -z "$existing" ] || action=replace

printf 'DOCKER_USERNAME=%s\nDOCKER_PAT=%s\n' "$user" "$token" |
  k create secret generic "$name" --from-env-file=/dev/stdin --dry-run=client -o yaml |
  k "$action" -f -
