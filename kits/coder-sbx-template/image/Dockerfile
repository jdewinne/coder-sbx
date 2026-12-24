# syntax=docker/dockerfile:1

# Workspace pod image: the sbx CLI and daemon on a Docker Hardened Images base,
# with docker-sbx from the DHI apt repository. Pulling the base needs
# `docker login dhi.io` on the host. The dev variant is required: the entrypoint
# is a shell script and packages are installed with apt.

# The Codex and Claude Code extensions, unpacked (about 1.6 GB). They are mounted
# into the microVM, because installing them there takes many minutes.
FROM dhi.io/debian-base:trixie-dev AS extensions
ARG TARGETARCH
# openai.codex-audio is part of the Codex extension's pack.
ARG CODEX_VERSION=26.1218.51550
ARG CODEX_AUDIO_VERSION=26.1218.51550
ARG CLAUDE_CODE_VERSION=2.1.357
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates curl unzip \
  && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
  case "$TARGETARCH" in amd64) p=linux-x64 ;; *) p="linux-$TARGETARCH" ;; esac; \
  get() { \
    curl -fsSL --retry 3 -o /tmp/e.vsix "https://open-vsx.org/api/$2"; \
    unzip -q /tmp/e.vsix 'extension/*' -d /tmp/e; \
    mkdir -p /extensions; mv /tmp/e/extension "/extensions/$1"; rm -r /tmp/e /tmp/e.vsix; \
  }; \
  v=$CODEX_VERSION; get openai.chatgpt "openai/chatgpt/$p/$v/file/openai.chatgpt-$v@$p.vsix"; \
  v=$CODEX_AUDIO_VERSION; get openai.codex-audio "openai/codex-audio/$v/file/openai.codex-audio-$v.vsix"; \
  v=$CLAUDE_CODE_VERSION; get anthropic.claude-code "anthropic/claude-code/$p/$v/file/anthropic.claude-code-$v@$p.vsix"; \
  chmod -R a+rX /extensions

FROM dhi.io/debian-base:trixie-dev

# 0.53 or later is needed behind Zscaler TLS inspection.
ARG DOCKER_SBX_VERSION=0.57.0-0

RUN apt-get update \
  && apt-get install -y --no-install-recommends "docker-sbx=${DOCKER_SBX_VERSION}" ca-certificates curl \
  && rm -rf /var/lib/apt/lists/*

# sbx refuses to start a sandbox with a workspace as root; see entrypoint.sh.
RUN echo 'sbx:x:1000:1000::/data/home:/bin/sh' >> /etc/passwd \
  && echo 'sbx:x:1000:' >> /etc/group

# /usr/local/share/agents is mounted read-only into the microVM.
COPY --from=extensions /extensions /usr/local/share/agents/extensions
COPY setup-agents.py /usr/local/share/agents/setup-agents.py
COPY agent-login.yaml /usr/local/share/agent-login/agent-login.yaml
COPY --chmod=0755 agent-login.sh /usr/local/bin/agent-login
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chmod=0755 sbx-up.sh /usr/local/bin/sbx-up
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
