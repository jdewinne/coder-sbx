# coder-sbx

A [Docker sandbox](https://docs.docker.com/ai/sandboxes/) environment that runs
[Coder](https://coder.com) on a single-node [k0s](https://k0sproject.io) cluster.
`sbxenv.yaml` layers these local kits:

| Kit | What it does |
| --- | --- |
| `kits/k0s` | Installs k0s and runs a single-node cluster at sandbox start |
| `kits/helm` | Adds the helm CLI (from the Docker Hardened Images helm image) |
| `kits/coder` | Installs PostgreSQL, a default StorageClass (local-path) and the Coder chart |
| `kits/coder-sbx-template` | Adds a Coder template that runs each workspace in a Docker Sandbox |

## Using Coder

The coder kit installs in the background at sandbox start; follow it with
`tail -f /var/log/coder-install.log`, or check `helm ls -n coder` inside the sandbox.

Coder is a NodePort service on `30080`, which `sbxenv.yaml` publishes on host
port `3000`:

```bash
open http://localhost:3000
```

The `coder-sbx-template` kit creates the admin user, so there is no need to sign
up. The email is `admin@example.com` (kit arg `adminEmail`) and the password is
generated for each cluster. Read both from inside the sandbox:

```bash
KUBECONFIG=~/.kube/config k0s kubectl -n coder get secret coder-admin \
  -o go-template='{{range $k, $v := .data}}{{$k}}: {{$v | base64decode}}{{"\n"}}{{end}}'
```

The admin is created after the workspace image is built, so wait for that
(`tail -f /var/log/coder-sbx-template-install.log`). If you sign up first, the
kit leaves your user alone and does not push the template. Without this kit, the
first user to sign up becomes the admin.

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

## Workspaces in a Docker Sandbox

The `docker-sbx` template starts a privileged pod that runs the `sbx` daemon.
The daemon creates one microVM per workspace and the Coder agent runs inside it,
so the terminal and code-server are in the sandbox, not in the pod. That sandbox
has its own network policy (`balanced`, plus Coder and `code-server.dev`, set in
`kits/coder-sbx-template/image/entrypoint.sh`). It is a test
template.

1. On the host, enable nested virtualization (Apple Silicon M3 or later), then
   create the sandbox. Expect microVMs to be slow when nested.

   ```bash
   sbx settings set platform.allowExperimentalFeatures true
   sbx settings set feature.sandbox-nested true
   ```

2. Inside the sandbox, check `ls -l /dev/kvm` and follow
   `tail -f /var/log/coder-sbx-template-install.log`.
3. Create the Docker credentials the pods sign in with. The script asks for
   your username and an access token, and stores them in the secret
   `docker-sbx-credentials`:

   ```bash
   ./scripts/create-docker-credentials.sh
   ```

   Without it, a workspace pod stays in `CreateContainerConfigError`, although
   Coder shows the build as `running`. Run the script again to change the token;
   restart a running workspace to pick it up.

4. Log in to Coder with the admin the kit created (see
   [Using Coder](#using-coder)), and create a workspace from `docker-sbx`.

All workspaces share that one Docker identity.

The pod image is built on `dhi.io/debian-base`, so the host needs
`docker login dhi.io`, as for the helm kit.

### On another cluster

Nodes need `/dev/kvm` and the namespace must allow privileged pods. Build
`kits/coder-sbx-template/image` for the node architecture, push it to a registry,
then:

```bash
coder templates push docker-sbx -d kits/coder-sbx-template/template \
  --variable namespace=<namespace> --variable image=<registry>/docker-sbx-coder:<tag>
```

