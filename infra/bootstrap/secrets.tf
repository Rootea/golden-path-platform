# Stand-in for an external secret store (Vault, cloud KMS): ESO syncs these into the app namespaces.
resource "kubernetes_namespace_v1" "platform_secrets" {
  metadata {
    name = "platform-secrets"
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
    name      = "orders-db-${each.key}"
    namespace = kubernetes_namespace_v1.platform_secrets.metadata[0].name
  }

  data_wo = {
    ORDERS_DB_PASSWORD = ephemeral.random_password.orders_db[each.key].result
  }
  data_wo_revision = var.orders_db_password_revision
}
