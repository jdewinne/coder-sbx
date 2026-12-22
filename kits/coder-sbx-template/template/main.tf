# Coder workspace backed by a Docker Sandbox: a privileged pod runs the sbx
# daemon, and the Coder agent runs inside a microVM that sbx starts.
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

variable "credentials_secret" {
  type        = string
  default     = "docker-sbx-credentials"
  description = "Secret with DOCKER_USERNAME and DOCKER_PAT, used for sbx login."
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
  dir  = "/workspace"

  startup_script = <<-EOT
    set -e
    # Not "curl | sh", which succeeds when the download fails.
    curl -fsSL -o /tmp/code-server-install.sh https://code-server.dev/install.sh
    sh /tmp/code-server-install.sh --method=standalone --prefix=/tmp/code-server
    /tmp/code-server/bin/code-server --auth none --port 13337 >/tmp/code-server.log 2>&1 &
  EOT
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
          env_from {
            secret_ref {
              name = var.credentials_secret
            }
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
