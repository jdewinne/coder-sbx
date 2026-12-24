# Coder workspace backed by a Docker Sandbox: a privileged pod runs the Coder
# agent and the sbx daemon; code-server and the terminal run inside a microVM
# that sbx starts, which holds neither the agent token nor user secrets.
terraform {
  required_providers {
    coder      = { source = "coder/coder" }
    kubernetes = { source = "hashicorp/kubernetes" }
  }
}

provider "coder" {}
provider "kubernetes" {}

variable "namespace" {
  type        = string
  default     = "coder"
  description = "Existing namespace for workspaces. It must allow privileged pods."
}

variable "image" {
  type        = string
  default     = "docker-sbx-coder:local"
  description = "Image built from image/Dockerfile. Use a registry reference on a real cluster."
}

data "coder_parameter" "cpu" {
  name         = "cpu"
  display_name = "Sandbox CPUs"
  type         = "number"
  default      = "2"
  mutable      = false
  validation {
    min = 1
    max = 16
  }
}

data "coder_parameter" "memory" {
  name         = "memory"
  display_name = "Sandbox memory (GB)"
  type         = "number"
  default      = "4"
  mutable      = false
  validation {
    min = 2
    max = 32
  }
}

data "coder_parameter" "codex" {
  name         = "codex"
  display_name = "Codex"
  description  = "Codex in code-server. Sign in with the \"Sign in to Codex\" app, or set the user secret OPENAI_API_KEY."
  type         = "bool"
  form_type    = "checkbox"
  default      = "false"
  mutable      = true
}

data "coder_parameter" "claude_code" {
  name         = "claude_code"
  display_name = "Claude Code"
  description  = "Claude Code in code-server. Sign in with the \"Sign in to Claude\" app, or set the user secret ANTHROPIC_API_KEY."
  type         = "bool"
  form_type    = "checkbox"
  default      = "false"
  mutable      = true
}

data "coder_provisioner" "me" {}
data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

locals {
  name = "coder-${data.coder_workspace.me.id}"
  labels = {
    "app.kubernetes.io/name"     = "coder-workspace"
    "app.kubernetes.io/instance" = "coder-workspace-${data.coder_workspace.me.id}"
    "com.coder.workspace.id"     = data.coder_workspace.me.id
    "com.coder.user.id"          = data.coder_workspace_owner.me.id
  }
}

resource "coder_agent" "main" {
  os   = "linux"
  arch = data.coder_provisioner.me.arch
  # Not /workspace: the microVM can write there, so the pod runs nothing in it.
  dir = "/data/home"

  startup_script  = "sbx-up"
  shutdown_script = "sbx stop workspace"

  # These would open in the pod rather than the microVM. Hiding them is not a
  # security boundary: the workspace owner can still reach the pod.
  display_apps {
    vscode                 = false
    vscode_insiders        = false
    web_terminal           = false
    ssh_helper             = false
    port_forwarding_helper = false
  }
}

resource "coder_app" "terminal" {
  agent_id     = coder_agent.main.id
  slug         = "terminal"
  display_name = "Sandbox terminal"
  icon         = "/icon/terminal.svg"
  command      = "sbx exec -it -w /workspace workspace bash"
  share        = "owner"
}

# These run in the pod, where sbx keeps the tokens.
resource "coder_app" "agent_login" {
  for_each = {
    for agent, app in {
      codex  = { name = "Codex", icon = "/icon/openai.svg", selected = data.coder_parameter.codex.value }
      claude = { name = "Claude", icon = "/icon/claude.svg", selected = data.coder_parameter.claude_code.value }
    } : agent => app if app.selected == "true"
  }

  agent_id     = coder_agent.main.id
  slug         = "login-${each.key}"
  display_name = "Sign in to ${each.value.name}"
  icon         = each.value.icon
  command      = "agent-login ${each.key}"
  share        = "owner"
}

resource "coder_app" "code-server" {
  agent_id     = coder_agent.main.id
  slug         = "code-server"
  display_name = "code-server"
  icon         = "/icon/code.svg"
  url          = "http://localhost:13337?folder=/workspace"
  subdomain    = false
  share        = "owner"

  healthcheck {
    url       = "http://localhost:13337/healthz"
    interval  = 5
    threshold = 30
  }
}

# /data holds sbx state (VM disks, image cache, credentials); /workspace is
# mounted into the microVM.
resource "kubernetes_persistent_volume_claim_v1" "disk" {
  for_each = { data = "30Gi", workspace = "5Gi" }

  metadata {
    name      = "${local.name}-${each.key}"
    namespace = var.namespace
    labels    = local.labels
  }
  wait_until_bound = false
  spec {
    access_modes = ["ReadWriteOnce"]
    resources {
      requests = { storage = each.value }
    }
  }
}

resource "kubernetes_deployment_v1" "main" {
  count            = data.coder_workspace.me.start_count
  wait_for_rollout = false

  metadata {
    name      = local.name
    namespace = var.namespace
    labels    = local.labels
  }

  spec {
    replicas = 1
    selector {
      match_labels = local.labels
    }
    strategy {
      type = "Recreate"
    }

    template {
      metadata {
        labels = local.labels
      }
      spec {
        automount_service_account_token  = false
        termination_grace_period_seconds = 120

        container {
          name              = "sbx"
          image             = var.image
          image_pull_policy = "IfNotPresent"

          security_context {
            privileged = true
          }

          env {
            name  = "CODER_URL"
            value = data.coder_workspace.me.access_url
          }
          env {
            name  = "CODER_AGENT_TOKEN"
            value = coder_agent.main.token
          }
          env {
            name  = "CODER_INIT_SCRIPT"
            value = base64encode(coder_agent.main.init_script)
          }
          env {
            name  = "SBX_CPUS"
            value = data.coder_parameter.cpu.value
          }
          env {
            name  = "SBX_MEMORY_GB"
            value = data.coder_parameter.memory.value
          }
          env {
            name  = "INSTALL_CODEX"
            value = data.coder_parameter.codex.value
          }
          env {
            name  = "INSTALL_CLAUDE_CODE"
            value = data.coder_parameter.claude_code.value
          }
          env {
            name  = "XDG_STATE_HOME"
            value = "/data/state"
          }
          env {
            name  = "XDG_CACHE_HOME"
            value = "/data/cache"
          }
          env {
            name  = "XDG_CONFIG_HOME"
            value = "/data/config"
          }
          env {
            name  = "CODER_AGENT_DEVCONTAINERS_ENABLE"
            value = "false"
          }

          # The limit leaves 2 GB for the daemon on top of the microVM.
          resources {
            requests = {
              cpu    = "500m"
              memory = "${data.coder_parameter.memory.value}Gi"
            }
            limits = {
              cpu    = data.coder_parameter.cpu.value
              memory = "${data.coder_parameter.memory.value + 2}Gi"
            }
          }

          volume_mount {
            name       = "data"
            mount_path = "/data"
          }
          volume_mount {
            name       = "workspace"
            mount_path = "/workspace"
          }
          volume_mount {
            name       = "kvm"
            mount_path = "/dev/kvm"
          }
        }

        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.disk["data"].metadata[0].name
          }
        }
        volume {
          name = "workspace"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.disk["workspace"].metadata[0].name
          }
        }
        # A node without KVM leaves the pod in ContainerCreating with a
        # "hostPath type check failed" event.
        volume {
          name = "kvm"
          host_path {
            path = "/dev/kvm"
            type = "CharDevice"
          }
        }
      }
    }
  }
}
