terraform {
  required_version = ">= 1.9"
  required_providers {
    docker = { source = "kreuzwerker/docker", version = "~> 4.7" }
    random = { source = "hashicorp/random", version = "~> 3.9" }
    tls    = { source = "hashicorp/tls", version = "~> 4.4" }
  }
}

variable "sources" {
  description = "Where Argo CD looks for applications: Git repositories, and the branch of each."
  type        = map(string)
  default = {
    "https://github.com/Nameless770/GitOps.git"  = "main"
    "https://github.com/Nameless770/Cliniqo.git" = "deploy"
  }
}

# ---------------------------------------------------------------- secrets ---
# Generated here, handed to the cluster once, never written to Git.

resource "random_password" "this" {
  for_each = toset(["db_owner", "db_app", "session", "argocd", "grafana"])
  length   = 40
  special  = false # two of them go inside postgres:// URLs
}

resource "tls_private_key" "postgres" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "postgres" {
  private_key_pem       = tls_private_key.postgres.private_key_pem
  dns_names             = ["postgres"]
  allowed_uses          = ["digital_signature", "server_auth"]
  validity_period_hours = 87600
  subject {
    common_name = "postgres"
  }
}

locals {
  password = { for name, p in random_password.this : name => p.result }

  secrets = {
    "cliniqo/cliniqo" = {
      DATABASE_URL   = "postgres://cliniqo_app:${local.password.db_app}@postgres:5432/cliniqo"
      SESSION_SECRET = local.password.session
    }
    "cliniqo/postgres" = {
      POSTGRES_PASSWORD      = local.password.db_owner
      APP_ROLE_PASSWORD      = local.password.db_app
      DATABASE_MIGRATION_URL = "postgres://cliniqo_owner:${local.password.db_owner}@postgres:5432/cliniqo"
    }
    "cliniqo/postgres-tls" = {
      "tls.crt" = tls_self_signed_cert.postgres.cert_pem
      "tls.key" = tls_private_key.postgres.private_key_pem
    }
    "monitoring/grafana" = {
      admin-user     = "admin"
      admin-password = local.password.grafana
    }
  }

  # What the server applies to itself at first boot. See argocd.yaml.
  manifests = {
    "secrets.yaml" = join("---\n", concat(
      [for ns in ["cliniqo", "monitoring"] : yamlencode({
        apiVersion = "v1", kind = "Namespace", metadata = { name = ns }
      })],
      [for path, data in local.secrets : yamlencode({
        apiVersion = "v1"
        kind       = "Secret"
        metadata   = { namespace = split("/", path)[0], name = split("/", path)[1] }
        stringData = data
      })],
    ))
    "argocd.yaml" = templatefile("${path.module}/argocd.yaml", { password_hash = random_password.this["argocd"].bcrypt_hash })
    "apps.yaml"   = templatefile("${path.module}/apps.yaml", { sources = var.sources })
  }
}

# ---------------------------------------------------------------- network ---

resource "docker_network" "platform" {
  name = "gitops"
  ipam_config {
    subnet  = "10.89.0.0/24"
    gateway = "10.89.0.1" # Docker picks this one anyway; unstated, every plan wants a new network
  }
}

# ----------------------------------------------------------------- server ---

resource "docker_container" "k3s" {
  name       = "gitops-k3s"
  hostname   = "gitops-k3s"
  image      = "rancher/k3s:v1.37.4-k3s1"
  command    = ["server"]
  privileged = true # k3s runs containers inside this one
  tmpfs      = { "/run" = "", "/var/run" = "" }

  # The cluster hits its own ceiling before it can starve other containers on this machine.
  memory      = 2816
  memory_swap = 4096

  networks_advanced {
    name         = docker_network.platform.name
    ipv4_address = "10.89.0.10" # k3s expects its address to survive a restart
  }

  # Loopback only: nothing here is reachable from the local network.
  ports {
    ip       = "127.0.0.1"
    internal = 80
    external = 8090
  }
  ports {
    ip       = "127.0.0.1"
    internal = 6443
    external = 6443
  }

  dynamic "upload" {
    for_each = local.manifests
    content {
      file    = "/var/lib/rancher/k3s/server/manifests/${upload.key}"
      content = upload.value
    }
  }

  healthcheck {
    test     = ["CMD", "kubectl", "get", "--raw=/readyz"]
    interval = "3s"
    timeout  = "5s"
    retries  = 60
  }
  wait         = true
  wait_timeout = 240

  provisioner "local-exec" {
    command     = "docker cp gitops-k3s:/etc/rancher/k3s/k3s.yaml kubeconfig"
    working_dir = path.module # a quoted path breaks under cmd on Windows
  }
}

# ---------------------------------------------------------------- outputs ---

output "urls" {
  value = {
    app     = "http://cliniqo.localhost:8090"
    argocd  = "http://argocd.localhost:8090 (admin)"
    grafana = "http://grafana.localhost:8090"
    alerts  = "http://prometheus.localhost:8090/alerts"
  }
}

output "argocd_password" {
  value     = local.password.argocd
  sensitive = true
}

output "grafana_password" {
  value     = local.password.grafana
  sensitive = true
}
