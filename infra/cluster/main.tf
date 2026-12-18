locals {
  kubeconfig_path = coalesce(var.kubeconfig_path, pathexpand("~/.kube/kind-${var.cluster_name}"))
}

resource "kind_cluster" "main" {
  name            = var.cluster_name
  node_image      = var.node_image
  kubeconfig_path = local.kubeconfig_path
  wait_for_ready  = true

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    networking {
      api_server_port = var.api_server_port
    }

    node {
      role = "control-plane"

      extra_port_mappings {
        container_port = 80
        host_port      = var.http_host_port
      }

      extra_port_mappings {
        container_port = 443
        host_port      = var.https_host_port
      }
    }

    dynamic "node" {
      for_each = range(var.worker_count)

      content {
        role = "worker"
      }
    }
  }
}
