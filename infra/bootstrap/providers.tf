provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}

provider "helm" {
  kubernetes = {
    config_path    = var.kubeconfig_path
    config_context = var.kube_context
  }
  # Isolated from the operator's own helm setup: a stale repo in their repositories.yaml breaks every chart lookup.
  repository_config_path = "${path.module}/.terraform/helm/repositories.yaml"
  repository_cache       = "${path.module}/.terraform/helm/cache"
}

# Token comes from GITHUB_TOKEN; only used when manage_github = true.
provider "github" {
  owner = var.github_owner
}
