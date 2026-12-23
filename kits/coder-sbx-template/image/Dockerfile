# syntax=docker/dockerfile:1

# Workspace pod image: the sbx CLI and daemon on a Docker Hardened Images base,
# with docker-sbx from the DHI apt repository. Pulling the base needs
# `docker login dhi.io` on the host. The dev variant is required: the entrypoint
# is a shell script and packages are installed with apt.
FROM dhi.io/debian-base:trixie-dev

# 0.53 or later is needed behind Zscaler TLS inspection.
ARG DOCKER_SBX_VERSION=0.57.0-0

RUN apt-get update \
  && apt-get install -y --no-install-recommends "docker-sbx=${DOCKER_SBX_VERSION}" ca-certificates curl \
  && rm -rf /var/lib/apt/lists/*

# sbx refuses to start a sandbox with a workspace as root; see entrypoint.sh.
RUN echo 'sbx:x:1000:1000::/data/home:/bin/sh' >> /etc/passwd \
  && echo 'sbx:x:1000:' >> /etc/group

COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chmod=0755 sbx-up.sh /usr/local/bin/sbx-up
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
