# random stays real: it has no API and its ephemeral resource must run as in production.
mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "github" {}

variables {
  kubeconfig_path = "kubeconfig"
  kube_context    = "kind-case"
  gitops_repo_url = "https://github.com/example/gitops.git"
}

run "rejects_non_kind_context" {
  command = plan

  variables {
    kube_context = "aks-prod"
  }

  expect_failures = [var.kube_context]
}

run "rejects_ssh_repo_url" {
  command = plan

  variables {
    gitops_repo_url = "git@github.com:example/gitops.git"
  }

  expect_failures = [var.gitops_repo_url]
}

run "private_repo_requires_username" {
  command = plan

  variables {
    gitops_repo_private = true
  }

  expect_failures = [var.gitops_repo_private]
}

run "github_requires_owner_and_repo" {
  command = plan

  variables {
    manage_github = true
  }

  expect_failures = [var.manage_github]
}

run "defaults" {
  command = plan

  assert {
    condition     = length(kubernetes_secret_v1.gitops_repo) == 0
    error_message = "A public repository must not get a credentials secret."
  }

  assert {
    condition     = toset(keys(kubernetes_secret_v1.orders_db)) == toset(["dev", "prod"])
    error_message = "Expected one orders-db seed secret per environment."
  }

  assert {
    condition     = length(github_repository_environment.main) == 0
    error_message = "GitHub environments must be opt-in."
  }
}

run "private_repo_gets_credentials" {
  command = plan

  variables {
    gitops_repo_private  = true
    gitops_repo_username = "example"
    gitops_repo_token    = "not-a-real-token"
  }

  assert {
    condition     = kubernetes_secret_v1.gitops_repo[0].metadata[0].labels["argocd.argoproj.io/secret-type"] == "repository"
    error_message = "Argo CD only reads repository secrets with the secret-type label."
  }
}
