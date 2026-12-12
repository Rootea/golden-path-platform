# Stand-in for an external secret store (Vault, cloud KMS): one namespace per environment, so a dev store can never read prod.
resource "kubernetes_namespace_v1" "platform_secrets" {
  for_each = var.environments

  metadata {
    name = "platform-secrets-${each.key}"
  }
}

ephemeral "random_password" "orders_db" {
  for_each = var.environments

  length  = 32
  special = false
}

resource "kubernetes_secret_v1" "orders_db" {
  for_each = var.environments

  metadata {
    name      = "orders-db"
    namespace = kubernetes_namespace_v1.platform_secrets[each.key].metadata[0].name
  }

  data_wo = {
    ORDERS_DB_PASSWORD = ephemeral.random_password.orders_db[each.key].result
  }
  data_wo_revision = var.orders_db_password_revision
}
