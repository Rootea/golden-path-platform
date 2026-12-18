variable "cluster_name" {
  description = "Name of the kind cluster. The kube context becomes kind-<cluster_name>."
  type        = string
  default     = "case"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,30}$", var.cluster_name))
    error_message = "cluster_name must be lowercase alphanumeric or '-', at most 31 characters."
  }
}

variable "http_host_port" {
  description = "Host port mapped to port 80 of the control-plane node (ingress HTTP)."
  type        = number
  default     = 8080
}

variable "https_host_port" {
  description = "Host port mapped to port 443 of the control-plane node (ingress HTTPS)."
  type        = number
  default     = 8443
}

variable "api_server_port" {
  description = "Host port of the Kubernetes API (127.0.0.1). Fixed: kind's random port lands in the ephemeral range, which Windows can reserve at boot."
  type        = number
  default     = 26443

  validation {
    condition     = var.api_server_port >= 1024 && var.api_server_port < 32768
    error_message = "api_server_port must be 1024-32767: ephemeral ranges (Linux 32768+, Windows/macOS 49152+) are shared with outgoing sockets and Windows reserves blocks of them at boot."
  }
}

variable "kubeconfig_path" {
  description = "File kind writes the kubeconfig to. Null means ~/.kube/kind-<cluster_name>; ~/.kube/config is never touched."
  type        = string
  default     = null
}

variable "node_image" {
  description = "kindest/node image pinned by digest (from the kind v0.33.0 release notes)."
  type        = string
  default     = "kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5"

  validation {
    condition     = can(regex("@sha256:[a-f0-9]{64}$", var.node_image))
    error_message = "node_image must be pinned by digest."
  }
}

variable "worker_count" {
  description = "Number of worker nodes. Nodes share the host CPU, so more nodes add overhead, not capacity."
  type        = number
  default     = 1

  validation {
    condition     = var.worker_count >= 0 && var.worker_count <= 3
    error_message = "worker_count must be between 0 and 3."
  }
}
