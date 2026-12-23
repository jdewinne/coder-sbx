# coder-sbx

A [Docker sandbox](https://docs.docker.com/ai/sandboxes/) environment that runs
[Coder](https://coder.com) on a single-node [k0s](https://k0sproject.io) cluster.
`sbxenv.yaml` layers these local kits:

| Kit | What it does |
| --- | --- |
| `kits/k0s` | Installs k0s and runs a single-node cluster at sandbox start |
| `kits/helm` | Adds the helm CLI (from the Docker Hardened Images helm image) |
| `kits/coder` | Installs PostgreSQL, a default StorageClass (local-path) and the Coder chart |
| `kits/coder-sbx-template` | Adds a Coder template that gives each workspace a Docker Sandbox |

## What runs where

```mermaid
flowchart LR
  subgraph host["Host"]
    browser["Browser"]
    subgraph outer["Docker Sandbox (microVM), created from sbxenv.yaml"]
      claude["Claude Code"]
      subgraph k0s["k0s cluster"]
        coder["Coder server"]
        db[("PostgreSQL")]
        subgraph pod["Workspace pod (privileged), one per workspace"]
          agent["Coder agent<br/>agent token, user secrets"]
          sbx["sbx daemon<br/>Docker login, GitHub token, AI logins and keys"]
          subgraph vm["Nested Docker Sandbox (microVM), no credentials"]
            ide["code-server"]
            term["Terminal, Git, coding agents"]
          end
        end
      end
    end
  end
  github["GitHub, OpenAI, Anthropic"]

  browser -->|"localhost:3000"| coder
  coder --> db
  coder <-->|"apps, user secrets"| agent
  agent -->|"GitHub token, AI keys"| sbx
  agent -->|"port 13337"| ide
  agent -->|"sbx exec"| term
  term -->|"HTTPS, placeholder token"| sbx
  sbx -->|"HTTPS, real token"| github
```

There are two levels of sandbox. The outer one keeps the cluster off your host.
The nested one keeps what runs in a workspace away from the credentials in its
pod; see [Workspaces in a Docker Sandbox](#workspaces-in-a-docker-sandbox).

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

The `docker-sbx` template starts a privileged pod that runs the Coder agent and
the `sbx` daemon. The daemon creates one microVM per workspace, and code-server
and the terminal run in it (see the [diagram](#what-runs-where)).

The microVM gets neither the Coder agent token nor your Coder user secrets, so
what runs there cannot use them to fetch your SSH key or other credentials from
Coder. code-server's port is published from the microVM to the pod, and
`/workspace` is shared between the two. The microVM has its own network policy
(`balanced` plus the hosts code-server installs from, set in
`kits/coder-sbx-template/image/sbx-up.sh`). It is a test template.

This separates you from what runs in the microVM, not from the pod. Use the
**Sandbox terminal** and **code-server** apps. `coder ssh` and desktop IDEs open
in the privileged pod, from which a user can likely take over the node, so only
give access to people you trust with it. Do not run Git or anything else in
`/workspace` from the pod: the microVM can write hooks and config there.

1. On the host, enable nested virtualization (Apple Silicon M3 or later), then
   create the sandbox. Expect microVMs to be slow when nested.

   ```bash
   sbx settings set platform.allowExperimentalFeatures true
   sbx settings set feature.sandbox-nested true
   ```

2. Inside the sandbox, check `ls -l /dev/kvm` and follow
   `tail -f /var/log/coder-sbx-template-install.log`.
3. Log in to Coder with the admin the kit created (see
   [Using Coder](#using-coder)). Under **Account > Secrets**, add these secrets,
   each with the environment variable of the same name:

   | Environment variable | Value |
   | --- | --- |
   | `DOCKER_USERNAME` | your Docker username |
   | `DOCKER_PAT` | a Docker access token |
   | `GITHUB_TOKEN` | optional: a fine-grained GitHub token |
   | `OPENAI_API_KEY` | optional: an OpenAI API key for Codex |
   | `ANTHROPIC_API_KEY` | optional: an Anthropic API key for Claude Code |

   The last three stay in the pod; `sbx` adds them to the microVM's HTTPS
   requests to that service. The microVM can use them, so limit what the token
   permits and set a spending limit on the keys. Coder stores secrets in plain
   text in its database unless
   [database encryption](https://coder.com/docs/admin/security/database-encryption)
   is configured.

4. Create a workspace from `docker-sbx`. Restart it after changing a secret.

The pod image is built on `dhi.io/debian-base`, so the host needs
`docker login dhi.io`, as for the helm kit.

### Codex and Claude Code

Tick **Codex** or **Claude Code** when you create the workspace, or later in its
settings. They are tabs in code-server's right-hand side bar, next to **Chat**;
if they are not shown, open the **…** menu there. That is separate from the
Copilot chat, which needs its own GitHub sign-in.

Sign in with your account (OAuth), using the apps on the workspace page:

- **Sign in to Codex** shows a link. After you sign in, your browser ends on an
  address that starts with `http://localhost:1455`. Paste that address in the
  app, within five minutes.
- **Sign in to Claude** shows a link, and asks for the code you get there.

Or set the user secrets `OPENAI_API_KEY` and `ANTHROPIC_API_KEY`. A key is used
instead of the login.

`sbx` keeps logins and keys in the pod. The microVM only has placeholders, which
`sbx` replaces on requests to that service. What runs in the microVM can still
use the login while the workspace runs. Clearing the checkbox signs out at the
next start.

- **Both agents run commands and change files without asking.** They can change
  anything in `/workspace` and use your GitHub token. To be asked, change
  `claudeCode.initialPermissionMode` in the settings of code-server, or set
  `approval_policy` and `sandbox_mode` in `~/.codex/config.toml`.
- Trust the folder when code-server asks. The agents are hidden in Restricted
  Mode.
- Use the apps to sign in, not the panels. The **Sign in to Claude** app first
  checks that `sbx` protects the login.
- Workspaces made with an older version of the template need to be created again.

The extensions are part of the workspace image (about 1.6 GB) and mounted
read-only into the microVM, so they do not update themselves. Their versions are
in `kits/coder-sbx-template/image/Dockerfile`. "Not compatible with the current
version of code-server" when installing another extension usually means that the
microVM cannot reach the extension store.

### On another cluster

Nodes need `/dev/kvm` and the namespace must allow privileged pods. Build
`kits/coder-sbx-template/image` for the node architecture, push it to a registry,
then:

```bash
coder templates push docker-sbx -d kits/coder-sbx-template/template \
  --variable namespace=<namespace> --variable image=<registry>/docker-sbx-coder:<tag>
```

