output "argocd_admin_password_command" {
  description = "Prints the initial Argo CD admin password (kept in the cluster, never in Terraform state)."
  value       = "kubectl -n ${helm_release.argocd.namespace} get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
}

output "argocd_port_forward_command" {
  description = "Opens the Argo CD UI on http://localhost:8081."
  value       = "kubectl -n ${helm_release.argocd.namespace} port-forward svc/argocd-server 8081:80"
}

output "orders_db_seed_secrets" {
  description = "Seed secrets ESO reads, per environment (namespace/name)."
  value       = { for env, s in kubernetes_secret_v1.orders_db : env => "${s.metadata[0].namespace}/${s.metadata[0].name}" }
}
