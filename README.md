# coder-sbx

A [Docker sandbox](https://docs.docker.com/ai/sandboxes/) environment that runs
[Coder](https://coder.com) on a single-node [k0s](https://k0sproject.io) cluster.
`sbxenv.yaml` layers these local kits:

| Kit | What it does |
| --- | --- |
| `kits/k0s` | Installs k0s and runs a single-node cluster at sandbox start |
| `kits/helm` | Adds the helm CLI (from the Docker Hardened Images helm image) |
| `kits/coder` | Installs PostgreSQL, a default StorageClass (local-path) and the Coder chart |

## Using Coder

The coder kit installs in the background at sandbox start; follow it with
`tail -f /var/log/coder-install.log`, or check `helm ls -n coder` inside the sandbox.

Coder is a NodePort service on `30080`, which `sbxenv.yaml` publishes on host
port `3000`. Open it and create the first (admin) user:

```bash
open http://localhost:3000
```

Sandbox creation fails if the host port is already taken. Give each additional
sandbox its own with `--env-arg hostPort=<port>`. If you change the kit's
`nodePort` arg, change `ports` in `sbxenv.yaml` to match.

For a sandbox that already exists, publish the port from the host:

```bash
sbx port publish <sandbox-name> 3000:30080/tcp
```

The agent user has `~/.kube/config`, so `helm` works directly and
`KUBECONFIG=~/.kube/config k0s kubectl -n coder get pods` inspects the cluster.

Kit args (`version`, `accessUrl`, `nodePort`, `postgresVersion`,
`localPathVersion`) are documented in `kits/coder/coder.yaml`.

The kit opens the firewall only for what the install needs (Coder chart repo,
ghcr.io, Docker Hub). Templates and workspaces will need more (for example the
Terraform registry); allow them with `sbx policy allow network`.
