#!/bin/sh
# Startup script of the Coder agent: sign in to Docker, create the workspace
# microVM and run code-server in it. Safe to run again.
#
# Reads these Coder user secrets (environment variables):
#   DOCKER_USERNAME, DOCKER_PAT   required, for sbx login
#   GITHUB_TOKEN                  optional; stays in the pod, and sbx adds it to
#                                 the microVM's requests to GitHub
#   OPENAI_API_KEY                optional; used by Codex
#   ANTHROPIC_API_KEY             optional; used by Claude Code
# The microVM gets a placeholder for the last two, which sbx replaces with the
# key on requests to that provider's API.
#
# Without a key, the agents use the OAuth logins made with agent-login.sh. sbx
# keeps those in the pod too; see agent-login.yaml.
#
# INSTALL_CODEX and INSTALL_CLAUDE_CODE ("true" or "false") come from the
# checkboxes of the workspace. An agent that is not selected gets no credentials.
set -eu

name=workspace
port=13337
agents=/usr/local/share/agents

if [ -z "${DOCKER_USERNAME:-}" ] || [ -z "${DOCKER_PAT:-}" ]; then
  echo "Add the Coder user secrets DOCKER_USERNAME and DOCKER_PAT (Account > Secrets), then restart the workspace." >&2
  exit 1
fi

codex=${INSTALL_CODEX:-false}
claude=${INSTALL_CLAUDE_CODE:-false}
[ "$codex" = true ] || OPENAI_API_KEY=
[ "$claude" = true ] || ANTHROPIC_API_KEY=

# sbx gets a minimal environment, so that neither it nor its daemon inherits the
# agent token or any user secret; values go over stdin.
sbx_() {
  env -i HOME="$HOME" PATH="$PATH" XDG_STATE_HOME="$XDG_STATE_HOME" \
    XDG_CACHE_HOME="$XDG_CACHE_HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" sbx "$@"
}

printf '%s' "$DOCKER_PAT" | sbx_ login --username "$DOCKER_USERNAME" --password-stdin

sbx_ daemon start --detach </dev/null >/tmp/sbx-daemon-start.log 2>&1 \
  || echo "sbx daemon start failed (see /tmp/sbx-daemon-start.log); continuing"
# Fails harmlessly once a policy exists (restarts, or an org-managed policy).
sbx_ policy init balanced </dev/null || echo "keeping the existing network policy"
# "balanced" blocks the code-server installer and its extension store (Open VSX).
# Without the store, code-server reports extensions as "not compatible".
sbx_ policy allow network \
  code-server.dev,open-vsx.org,openvsx.eclipsecontent.org </dev/null

if [ -n "${GITHUB_TOKEN:-}" ]; then
  printf '%s' "$GITHUB_TOKEN" | sbx_ secret set github --force
else
  # Drop a token left over from an earlier start.
  sbx_ secret rm github --force </dev/null >/dev/null 2>&1 || true
fi

# Sign out of an agent that is no longer selected.
[ "$codex" = true ] || sbx_ secret rm openai --force </dev/null >/dev/null 2>&1 || true
[ "$claude" = true ] || sbx_ secret rm anthropic --force </dev/null >/dev/null 2>&1 || true

# sbx asks before a kit may use a login. Nobody is there to answer, so approve
# our kit here. This file holds hosts, not secrets. sbx reads it from ~/.config,
# not from XDG_CONFIG_HOME.
mkdir -p "$HOME/.config/sbx"
cat >"$HOME/.config/sbx/credentials.yaml" <<'YAML'
bindings:
  openai:
    oauth:
      domains: [chatgpt.com, auth.openai.com]
  anthropic:
    oauth:
      domains: [api.anthropic.com, platform.claude.com]
YAML

# Custom secrets, because the "shell" sandbox gets no placeholder for sbx's
# built-in openai and anthropic secrets. Usage: agent_key HOST ENV PLACEHOLDER KEY
agent_key() {
  # Also drops a key left over from an earlier start.
  sbx_ secret rm --placeholder "$3" --force </dev/null >/dev/null 2>&1 || true
  [ -n "$4" ] || return 0
  printf '%s' "$4" | sbx_ secret set-custom --host "$1" --env "$2" \
    --placeholder "$3" --value-stdin \
    || echo "could not store $2; the agent that uses it will not work" >&2
}
openai_placeholder=sk-placeholder-openai-from-coder-secret
anthropic_placeholder=sk-ant-placeholder-from-coder-secret
agent_key api.openai.com OPENAI_API_KEY "$openai_placeholder" "${OPENAI_API_KEY:-}"
agent_key api.anthropic.com ANTHROPIC_API_KEY "$anthropic_placeholder" "${ANTHROPIC_API_KEY:-}"

sbx_ ls -q </dev/null | grep -qx "$name" || sbx_ create --name "$name" \
  --cpus "$SBX_CPUS" --memory "${SBX_MEMORY_GB}g" --kit /usr/local/share/agent-login \
  shell /workspace "$agents:ro" </dev/null

# Starting a stopped microVM can fail the first time after a restart.
for try in 1 2 3; do
  sbx_ exec "$name" true </dev/null && break
  sleep 5
done

sbx_ exec "$name" sh -c '
  if [ ! -x /tmp/code-server/bin/code-server ]; then
    set -e
    # Not "curl | sh", which succeeds when the download fails.
    curl -fsSL -o /tmp/code-server-install.sh https://code-server.dev/install.sh
    sh /tmp/code-server-install.sh --method=standalone --prefix=/tmp/code-server
  fi
' </dev/null

# A microVM from an older version of this template has no agents and no protected
# logins. It is not replaced, because that would delete what is in it.
if { [ "$codex" = true ] || [ "$claude" = true ]; } \
  && ! sbx_ exec "$name" test -d "$agents" </dev/null; then
  echo "Codex and Claude Code need a new workspace: this one was made with an older template." >&2
  codex=false claude=false OPENAI_API_KEY='' ANTHROPIC_API_KEY=''
fi

# Codex: no approval prompts, and without a key, the OAuth login through sbx.
# This is the system-wide file, so ~/.codex/config.toml overrides it.
sbx_ exec -u root "$name" sh -c '
  config=/etc/codex/config.toml
  [ "$1" = true ] || { rm -f "$config"; exit 0; }
  mkdir -p /etc/codex
  {
    echo "approval_policy = \"never\""
    echo "sandbox_mode = \"danger-full-access\""
    [ -n "$2" ] || cat <<TOML
forced_login_method = "api"
model_provider = "sbx"

[model_providers.sbx]
name = "OpenAI"
base_url = "https://chatgpt.com/backend-api/codex"
wire_api = "responses"
experimental_bearer_token = "oai-oat01-proxy-managed"
requires_openai_auth = false
TOML
  } >"$config"
' sh "$codex" "${OPENAI_API_KEY:+yes}" </dev/null

# Codex reads its key from auth.json. Leave a file that is not ours alone.
sbx_ exec "$name" sh -c '
  auth="$HOME/.codex/auth.json"
  if [ -e "$auth" ] && ! grep -q "$1" "$auth"; then
    echo "keeping the existing $auth"
  elif [ -n "$2" ]; then
    mkdir -p "$HOME/.codex"
    printf "{\"auth_mode\": \"apikey\", \"OPENAI_API_KEY\": \"%s\"}\n" "$1" >"$auth"
  else
    rm -f "$auth"
  fi
' sh "$openai_placeholder" "${OPENAI_API_KEY:+yes}" </dev/null

# Before code-server starts, so that it finds the extensions.
set --
[ "$codex" != true ] || set -- "$@" codex
[ "$claude" != true ] || set -- "$@" claude
sbx_ exec "$name" sh -c '[ ! -d "$0" ] || exec python3 -I "$0/setup-agents.py" "$@"' \
  "$agents" "$@" </dev/null \
  || echo "could not set up the agents in code-server" >&2

# Claude Code reads its settings from the environment of code-server.
set --
[ "$claude" != true ] || set -- "$@" CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
[ -z "${ANTHROPIC_API_KEY:-}" ] || set -- "$@" "ANTHROPIC_API_KEY=$anthropic_placeholder"

# sbx stops a microVM that has no session attached, so code-server runs in the
# foreground of one that is left running. It listens on all of the microVM's
# interfaces so that the port can be published.
pid=/tmp/code-server-session.pid
if ! kill -0 "$(cat $pid 2>/dev/null)" 2>/dev/null; then
  sbx_ exec "$name" env "$@" /tmp/code-server/bin/code-server \
    --auth none --bind-addr "0.0.0.0:$port" </dev/null >/tmp/code-server.log 2>&1 &
  echo $! >$pid
fi

# Published on the pod's loopback, where the agent reaches it.
sbx_ port ls "$name" </dev/null | grep -qw "$port" \
  || sbx_ port publish "$name" "$port:$port" </dev/null
