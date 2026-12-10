# vSphere quickstart

0. Connect to the VPN. You need network access to the vCenter server and valid credentials,
   otherwise provisioning fails.
1. Prepare a cloud-init template (see [README](README.md#template-prerequisites); OVA-derived templates are handled automatically).
2. Export credentials:
   ```bash
   export VSPHERE_SERVER=vcenter.example.com VSPHERE_USER=... VSPHERE_PASSWORD=...
   ```
   If vCenter uses a self-signed certificate (`x509: certificate is not trusted`), set
   `vsphere_allow_unverified_ssl = true` in `terraform.tfvars` or export `VSPHERE_ALLOW_UNVERIFIED_SSL=true`.
3. Create the variables file:
   ```bash
   cp tofu/vsphere/modules/cluster_nodes/terraform.tfvars.example \
      tofu/vsphere/modules/cluster_nodes/terraform.tfvars
   ```
   Edit it for your datacenter, network, template and SSH keys.
4. Provision and generate the Ansible inventory:
   ```bash
   make infra-up PROVIDER=vsphere DISTRO=rke2 ENV=default
   ```
5. Deploy the cluster:
   ```bash
   make cluster DISTRO=rke2 ENV=default PROVIDER=vsphere
   ```
6. Tear down:
   ```bash
   make infra-down PROVIDER=vsphere DISTRO=rke2 ENV=default
   ```
