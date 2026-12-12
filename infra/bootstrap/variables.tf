variable "argocd_apps_chart_version" {
  description = "Version of the argo-helm argocd-apps chart that creates the root Application."
  type        = string
  default     = "2.0.10"
}

variable "argocd_chart_version" {
  description = "Version of the argo-helm argo-cd chart."
  type        = string
  default     = "10.20.6"
}

variable "environments" {
  description = "Environments that get their own orders-db password seed."
  type        = set(string)
  default     = ["dev", "prod"]
}

variable "github_owner" {
  description = "GitHub user or organisation that owns the repository. Required when manage_github = true."
  type        = string
  default     = null
}

variable "github_repository" {
  description = "Repository name (without owner). Required when manage_github = true."
  type        = string
  default     = null
}

variable "gitops_repo_private" {
  description = "Whether Argo CD needs credentials to read the GitOps repository."
  type        = bool
  default     = false

  validation {
    condition     = !var.gitops_repo_private || var.gitops_repo_username != null
    error_message = "gitops_repo_username is required when gitops_repo_private = true."
  }
}

variable "gitops_repo_token" {
  description = "Read-only token for a private GitOps repository. Ephemeral: never stored in plan or state."
  type        = string
  default     = null
  ephemeral   = true
  sensitive   = true
}

variable "gitops_repo_token_revision" {
  description = "Bump to push a rotated gitops_repo_token into the cluster."
  type        = number
  default     = 1
}

variable "gitops_repo_url" {
  description = "HTTPS clone URL of the GitOps repository Argo CD watches."
  type        = string

  validation {
    condition     = can(regex("^https://github\\.com/[^/]+/[^/]+\\.git$", var.gitops_repo_url))
    error_message = "gitops_repo_url must look like https://github.com/<owner>/<repo>.git."
  }
}

variable "gitops_repo_username" {
  description = "GitHub login that owns gitops_repo_token."
  type        = string
  default     = null
}

variable "gitops_revision" {
  description = "Branch or tag the root Application tracks."
  type        = string
  default     = "main"
}

variable "gitops_root_path" {
  description = "Directory of Argo CD Applications/ApplicationSets that the root Application syncs."
  type        = string
  default     = "gitops/argocd"
}

variable "kube_context" {
  description = "Kube context to bootstrap. Only kind clusters are accepted."
  type        = string

  validation {
    condition     = startswith(var.kube_context, "kind-")
    error_message = "Refusing to bootstrap a non-kind context."
  }
}

variable "kubeconfig_path" {
  description = "Kubeconfig file written by the cluster root module."
  type        = string
}

variable "manage_github" {
  description = "Create dev/prod GitHub environments (prod requires a reviewer). Needs a public repo or a paid plan."
  type        = bool
  default     = false

  validation {
    condition     = !var.manage_github || (var.github_owner != null && var.github_repository != null)
    error_message = "github_owner and github_repository are required when manage_github = true."
  }
}

variable "orders_db_password_revision" {
  description = "Bump to generate and push new orders-db passwords."
  type        = number
  default     = 1
}
