# syntax=docker/dockerfile:1

# Only ships the template and image sources into the sandbox; the startup hook
# builds and pushes them.
FROM scratch
COPY image /usr/local/share/coder-sbx-template/image
COPY template /usr/local/share/coder-sbx-template/template
