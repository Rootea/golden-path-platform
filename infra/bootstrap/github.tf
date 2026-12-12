data "github_user" "current" {
  count = var.manage_github ? 1 : 0

  username = ""
}

resource "github_repository_environment" "main" {
  for_each = var.manage_github ? var.environments : toset([])

  environment         = each.key
  repository          = var.github_repository
  prevent_self_review = false

  dynamic "reviewers" {
    for_each = each.key == "prod" ? [1] : []

    content {
      users = [data.github_user.current[0].id]
    }
  }
}
