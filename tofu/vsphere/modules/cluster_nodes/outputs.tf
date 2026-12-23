output "fqdn" {
  description = "API endpoint: var.fqdn when set, otherwise the master node IP."
  value       = var.fqdn != "" ? var.fqdn : local.node_ip[local.master_name]
}

output "kube_api_host" {
  description = "IP of the cluster-init master node (first etcd node, else first cp node)."
  value       = local.node_ip[local.master_name]
}

output "node_ips" {
  description = "Guest IP address per node name."
  value       = local.node_ip
}

output "cluster_nodes_json" {
  description = "Complete node metadata for bridge script consumption (schema_version 2)."
  value = jsonencode({
    type = "cluster_nodes"
    metadata = {
      schema_version  = 2
      kube_api_host   = local.node_ip[local.master_name]
      fqdn            = var.fqdn != "" ? var.fqdn : local.node_ip[local.master_name]
      ssh_user        = var.ssh_user
      ssh_private_key = var.private_ssh_key
      airgap          = false
      arch            = var.arch
      run_id          = var.run_id
      qa_infra_sha    = var.qa_infra_sha
    }
    # local.node_names order keeps master first; a map iteration would sort it after etcd-cp-N.
    nodes = [
      for node in local.node_names : {
        name        = node.name
        roles       = node.role
        public_ip   = local.node_ip[node.name]
        private_ip  = local.node_ip[node.name]
        instance_id = vsphere_virtual_machine.node[node.name].uuid
        os          = "linux"
      }
    ]
    bastion = null
  })
}
