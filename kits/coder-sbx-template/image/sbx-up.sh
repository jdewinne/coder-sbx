#!/bin/sh
# Startup script of the Coder agent: sign in to Docker, create the workspace
# microVM and run code-server in it. Safe to run again.
#
# Reads these Coder user secrets (environment variables):
#   DOCKER_USERNAME, DOCKER_PAT   required, for sbx login
#   GITHUB_TOKEN                  optional; stays in the pod, and sbx adds it to
#                                 the microVM's requests to GitHub
#   CODEX_ACCESS_TOKEN or OPENAI_API_KEY
#                                 optional; adds Codex to code-server
#   CLAUDE_CODE_OAUTH_TOKEN or ANTHROPIC_API_KEY
#                                 optional; adds Claude Code to code-server
# The first of each pair uses a subscription (ChatGPT or Claude) and wins when
# both are set. The microVM only gets placeholders for these four; sbx replaces
# them with the real value on requests to the provider.
set -eu

name=workspace
port=13337

if [ -z "${DOCKER_USERNAME:-}" ] || [ -z "${DOCKER_PAT:-}" ]; then
  echo "Add the Coder user secrets DOCKER_USERNAME and DOCKER_PAT (Account > Secrets), then restart the workspace." >&2
  exit 1
fi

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

# Which credential each agent uses: token, key or none.
codex_auth=none
[ -z "${OPENAI_API_KEY:-}" ] || codex_auth=key
[ -z "${CODEX_ACCESS_TOKEN:-}" ] || codex_auth=token
claude_auth=none
[ -z "${ANTHROPIC_API_KEY:-}" ] || claude_auth=key
[ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] || claude_auth=token

# These fixed strings are all that the microVM sees. The prefixes matter: Codex
# rejects an access token that does not start with "at-".
codex_token_placeholder=at-placeholder-codex-from-coder-secret
openai_key_placeholder=sk-placeholder-openai-from-coder-secret
claude_token_placeholder=sk-ant-oat01-placeholder-from-coder-secret
anthropic_key_placeholder=sk-ant-placeholder-from-coder-secret

# Custom secrets, because the "shell" sandbox gets no placeholder for sbx's
# built-in openai and anthropic secrets, and those take no subscription token.
# The secret is read from stdin. Usage: store_secret ENV PLACEHOLDER HOST...
store_secret() {
  env_name=$1 placeholder=$2
  shift 2
  for host in "$@"; do
    set -- "$@" --host "$host"
    shift
  done
  sbx_ secret set-custom "$@" --env "$env_name" --placeholder "$placeholder" --value-stdin \
    || echo "could not store $env_name; the agent that uses it will not work" >&2
}

# Drop what an earlier start stored, then store what is in use now.
for placeholder in "$codex_token_placeholder" "$openai_key_placeholder" \
  "$claude_token_placeholder" "$anthropic_key_placeholder"; do
  sbx_ secret rm --placeholder "$placeholder" --force </dev/null >/dev/null 2>&1 || true
done
case $codex_auth in
  token)
    case $CODEX_ACCESS_TOKEN in
      at-*) ;;
      *) echo "CODEX_ACCESS_TOKEN does not start with at-; Codex may not work with it" >&2 ;;
    esac
    printf '%s' "$CODEX_ACCESS_TOKEN" \
      | store_secret CODEX_ACCESS_TOKEN "$codex_token_placeholder" auth.openai.com chatgpt.com
    ;;
  key)
    printf '%s' "$OPENAI_API_KEY" \
      | store_secret OPENAI_API_KEY "$openai_key_placeholder" api.openai.com
    ;;
esac
case $claude_auth in
  token)
    printf '%s' "$CLAUDE_CODE_OAUTH_TOKEN" \
      | store_secret CLAUDE_CODE_OAUTH_TOKEN "$claude_token_placeholder" api.anthropic.com
    ;;
  key)
    printf '%s' "$ANTHROPIC_API_KEY" \
      | store_secret ANTHROPIC_API_KEY "$anthropic_key_placeholder" api.anthropic.com
    ;;
esac

sbx_ ls -q </dev/null | grep -qx "$name" || sbx_ create --name "$name" \
  --cpus "$SBX_CPUS" --memory "${SBX_MEMORY_GB}g" shell /workspace </dev/null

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

# Codex reads an API key from auth.json: write the placeholder there, or remove it
# when no key is used. Leave a file that is not ours alone.
sbx_ exec "$name" sh -c '
  codex_auth=$1 placeholder=$2 file="$HOME/.codex/auth.json"
  if [ -e "$file" ] && ! grep -q "$placeholder" "$file"; then
    echo "keeping the existing $file"
  elif [ "$codex_auth" = key ]; then
    mkdir -p "$HOME/.codex"
    printf "{\"auth_mode\": \"apikey\", \"OPENAI_API_KEY\": \"%s\"}\n" "$placeholder" >"$file"
  else
    rm -f "$file"
  fi
' sh "$codex_auth" "$openai_key_placeholder" </dev/null

# The other credentials are read from the environment of code-server. These are
# placeholders too.
set --
[ "$codex_auth" != token ] || set -- "$@" "CODEX_ACCESS_TOKEN=$codex_token_placeholder"
case $claude_auth in
  token) set -- "$@" "CLAUDE_CODE_OAUTH_TOKEN=$claude_token_placeholder" ;;
  key) set -- "$@" "ANTHROPIC_API_KEY=$anthropic_key_placeholder" ;;
esac
[ "$claude_auth" = none ] || set -- "$@" CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1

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

# Last, because the downloads are large (Codex is about 470 MB) and code-server
# is usable meanwhile. A failure here does not fail the workspace.
extension() {
  sbx_ exec "$name" sh -c '
    cs=/tmp/code-server/bin/code-server
    "$cs" --list-extensions | grep -qix "$1" || "$cs" --install-extension "$1"
  ' sh "$1" </dev/null || echo "could not install $1; install it from the Extensions view" >&2
}
[ "$codex_auth" = none ] || extension openai.chatgpt
[ "$claude_auth" = none ] || extension anthropic.claude-code
