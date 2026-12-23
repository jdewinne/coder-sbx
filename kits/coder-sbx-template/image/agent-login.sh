#!/bin/sh
# Command of the "Sign in to Codex" and "Sign in to Claude" apps. It runs in the
# pod, where sbx keeps the tokens. Usage: agent-login codex|claude
set -eu

# Coder shows a disconnected terminal when this script ends, so keep the result
# on screen until the window is closed.
trap 'printf "\nYou can close this window.\n"; cat >/dev/null' EXIT

sbx_() {
  env -i HOME="$HOME" PATH="$PATH" TERM="${TERM:-xterm}" XDG_STATE_HOME="$XDG_STATE_HOME" \
    XDG_CACHE_HOME="$XDG_CACHE_HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" sbx "$@"
}

# The apps are available before sbx-up has created the microVM.
wait_for_workspace() {
  for try in $(seq 1 120); do
    ! sbx_ exec workspace true </dev/null >/dev/null 2>&1 || return 0
    [ "$try" != 1 ] || echo "Waiting for the workspace to start..."
    sleep 5
  done
  echo "The workspace did not start. See the startup log on the workspace page."
  return 1
}

codex() {
  log=$(mktemp)
  sbx_ secret set openai --oauth --force </dev/null >"$log" 2>&1 &
  login=$!
  for _ in $(seq 1 30); do
    grep -q '^https://' "$log" && break
    kill -0 "$login" 2>/dev/null || break
    sleep 1
  done
  if ! grep '^https://' "$log"; then
    cat "$log"
    return 1
  fi
  cat <<'TEXT'

1. Open the link above and sign in, within five minutes.
2. Your browser ends on an address that starts with http://localhost:1455.
   It may show an error, or a page from another program. Copy that address.
3. Paste it here and press Enter.

TEXT
  printf 'Address: '
  read -r url
  case "$url" in
    "http://localhost:1455/auth/callback?"*) ;;
    *)
      kill "$login" 2>/dev/null || true
      echo "That is not the address of the sign-in. Close this and try again."
      return 1
      ;;
  esac
  # sbx listens on this address in the pod.
  curl -fsS --noproxy '*' --max-time 60 -o /dev/null "$url" || true
  if wait "$login"; then
    echo "Signed in. Codex in code-server uses this login now."
  else
    tail -n 1 "$log"
    return 1
  fi
}

claude() {
  # This login runs in the microVM. Only start it when sbx answers the token
  # request itself; otherwise the real tokens would end up there. sbx refuses
  # this empty request with "proxy: OAuth request denied (unrecognized grant)",
  # and with another reason when the login is not approved.
  reply=$(sbx_ exec workspace curl -sS --max-time 60 -X POST -d '{}' \
    https://platform.claude.com/v1/oauth/token </dev/null) || true
  case "$reply" in
    proxy:*"unrecognized grant"*) ;;
    *)
      echo "Not signing in: sbx does not protect the Claude login in this workspace."
      echo "The answer to the check was: ${reply:-(none)}"
      return 1
      ;;
  esac
  sbx_ exec -it workspace \
    /usr/local/share/agents/extensions/anthropic.claude-code/resources/native-binary/claude auth login
}

case "${1:-}" in
  codex | claude)
    wait_for_workspace
    "$1"
    ;;
  *) echo "usage: agent-login codex|claude" >&2; exit 2 ;;
esac
