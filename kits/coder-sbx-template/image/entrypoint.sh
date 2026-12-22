#!/bin/sh
# Workspace pod entrypoint: run the sbx daemon, create one microVM for the
# workspace and run the Coder agent inside it. Coder users therefore land in the
# microVM, never in this privileged pod.
set -eu

name=workspace

if [ ! -c /dev/kvm ]; then
  echo "no /dev/kvm: the node needs KVM (bare metal or nested virtualization)" >&2
  exit 1
fi

# sbx refuses to start a sandbox with a workspace as root, so prepare the
# volumes as root and continue as an unprivileged user that can open /dev/kvm.
if [ "$(id -u)" = 0 ]; then
  mkdir -p /data/home
  chown 1000:1000 /data /data/home /workspace
  exec setpriv --reuid=1000 --regid=1000 --groups="$(stat -c %g /dev/kvm)" \
    env HOME=/data/home "$0"
fi

printf '%s' "${DOCKER_PAT:?DOCKER_PAT is required}" \
  | sbx login --username "${DOCKER_USERNAME:?DOCKER_USERNAME is required}" --password-stdin
unset DOCKER_PAT

sbx daemon start --detach
# Fails harmlessly once a policy exists (restarts, or an org-managed policy).
sbx policy init balanced || echo "keeping the existing network policy"

# The agent in the microVM has to reach Coder.
host=${CODER_URL#*://}
host=${host%%/*}
case "$host" in
  *:*) ;;
  *) case "$CODER_URL" in https://*) host="$host:443" ;; *) host="$host:80" ;; esac ;;
esac
sbx policy allow network "$host"
# The template's startup script installs code-server, and "balanced" blocks its
# installer. The release itself comes from GitHub, which "balanced" allows.
sbx policy allow network code-server.dev

sbx ls -q | grep -qx "$name" || sbx create --name "$name" \
  --cpus "$SBX_CPUS" --memory "${SBX_MEMORY_GB}g" shell /workspace

trap 'sbx stop "$name"; exit 0' TERM INT
# The init script downloads the agent and execs it, so this stays attached for
# the life of the workspace.
sbx exec \
  -e CODER_AGENT_TOKEN="$CODER_AGENT_TOKEN" \
  -e CODER_INIT_SCRIPT="$CODER_INIT_SCRIPT" \
  "$name" sh -c 'printf %s "$CODER_INIT_SCRIPT" | base64 -d | sh' &
wait $!
