# syntax=docker/dockerfile:1

# Declared before the first FROM so it can select the base image tag; it is
# set from the kit's `version` arg (buildArg: HELM_VERSION in helm.yaml).
ARG HELM_VERSION

# Docker Hardened Images build of helm. The runtime variant has no shell or
# package manager, so we only copy the binary out of it. Building this needs
# `docker login dhi.io` on the host.
FROM dhi.io/helm:${HELM_VERSION} AS helm

# Only the binary lands in the sandbox filesystem, as an overlay.
FROM scratch
COPY --from=helm /usr/bin/helm /usr/local/bin/helm
