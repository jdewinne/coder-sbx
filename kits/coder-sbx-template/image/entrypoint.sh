#!/bin/sh
# Workspace pod entrypoint: run the Coder agent in the pod. Its startup script
# (sbx-up.sh) creates the microVM. The agent token, and the user secrets that
# Coder delivers to the agent, stay here and never enter the microVM.
set -eu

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

# The init script downloads the agent and execs it.
printf '%s' "${CODER_INIT_SCRIPT:?CODER_INIT_SCRIPT is required}" | base64 -d > /tmp/coder-init.sh
unset CODER_INIT_SCRIPT
exec sh /tmp/coder-init.sh
