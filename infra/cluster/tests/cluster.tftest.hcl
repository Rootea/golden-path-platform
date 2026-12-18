mock_provider "kind" {}

run "default_topology" {
  command = plan

  assert {
    condition     = length(kind_cluster.main.kind_config[0].node) == 2
    error_message = "Default cluster is one control-plane and one worker."
  }

  assert {
    condition     = kind_cluster.main.kubeconfig_path == pathexpand("~/.kube/kind-case")
    error_message = "The kubeconfig must not default to ~/.kube/config."
  }

  assert {
    condition     = kind_cluster.main.kind_config[0].networking[0].api_server_port == 26443
    error_message = "The API port is fixed outside the ephemeral ranges."
  }
}

run "rejects_ephemeral_api_port" {
  command = plan

  variables {
    api_server_port = 57954 # a kind random port that Windows reserved at boot
  }

  expect_failures = [var.api_server_port]
}

run "rejects_unpinned_node_image" {
  command = plan

  variables {
    node_image = "kindest/node:v1.37.0"
  }

  expect_failures = [var.node_image]
}

run "rejects_too_many_workers" {
  command = plan

  variables {
    worker_count = 5
  }

  expect_failures = [var.worker_count]
}
