output "context_name" {
  description = "Kube context of the cluster (kind-<cluster_name>)."
  value       = kind_cluster.main.context_name
}

output "endpoint" {
  description = "Kubernetes API server endpoint."
  value       = kind_cluster.main.endpoint
}

output "kubeconfig_path" {
  description = "Kubeconfig file of the cluster; export KUBECONFIG to this path."
  value       = kind_cluster.main.kubeconfig_path
}
