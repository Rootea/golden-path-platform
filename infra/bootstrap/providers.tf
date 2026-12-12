provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}

provider "helm" {
  kubernetes = {
    config_path    = var.kubeconfig_path
    config_context = var.kube_context
  }
}

# Token comes from GITHUB_TOKEN; only used when manage_github = true.
provider "github" {
  owner = var.github_owner
}
