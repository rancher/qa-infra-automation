# vSphere `cluster_nodes`

Clones a cloud-init enabled VM template into the nodes of an RKE2/K3s cluster and emits
`cluster_nodes_json` for `scripts/generate_inventory.py`. Linux nodes only, DHCP addressing.
No load balancer or DNS is created: `fqdn` is `var.fqdn` when set, otherwise the master IP.

## Network access

Provisioning needs VPN connectivity to the network that hosts vCenter, plus valid credentials.
Connect to the VPN and confirm you can reach `vsphere_server` and sign in before running
`tofu apply` or `make infra-up`; otherwise provisioning fails. The nodes must also be reachable
from the machine running Ansible (normally over the same VPN).

## Template prerequisites

- cloud-init with the VMware datasource (reads `guestinfo.userdata` / `guestinfo.metadata`).
- `open-vm-tools` running, so vSphere can report the guest IP.
- DHCP on `vsphere_network`, reachable from the host running Ansible.
- OVA-derived templates (for example Ubuntu cloud images) that use ISO vApp transport are detected
  automatically: each clone gets a client CD-ROM, and its hostname, instance-id and user-data are
  also sent as vApp properties, because the OVF datasource ignores guestinfo. Without this every
  clone keeps the template hostname and RKE2 rejects agents with a duplicate node name. If your
  template names these properties differently, set `vapp_property_names`.
- Set `vsphere_firmware` to the template's firmware (`bios` or `efi`); a clone must match.

## Inputs

| Variable | Default | Description |
|---|---|---|
| `vsphere_server` / `vsphere_user` / `vsphere_password` | `null` | Fall back to `VSPHERE_SERVER` / `VSPHERE_USER` / `VSPHERE_PASSWORD`. |
| `vsphere_allow_unverified_ssl` | `false` | Skip vCenter TLS verification (lab only). |
| `vsphere_datacenter`, `vsphere_compute_cluster`, `vsphere_datastore`, `vsphere_network`, `vsphere_template` | required | Placement and template names. |
| `vsphere_firmware` | `bios` | Template firmware, `bios` or `efi`. |
| `vsphere_folder` | `""` | Optional VM folder. |
| `vsphere_hostname_prefix` | required | VM name prefix; must stay a valid DNS label. |
| `ssh_user` | required | User created by cloud-init and used by Ansible. |
| `public_ssh_key` | required | Path to the public key installed on every node. |
| `private_ssh_key` | `""` | Path echoed into `cluster_nodes_json` for Ansible. |
| `fqdn` | `""` | Optional pre-provisioned DNS name or external LB. |
| `num_cpus` / `memory_mb` | `4` / `8192` | Per-node defaults; overridable per group in `nodes`. |
| `disk_size_gb` | `0` | Root disk GiB; never smaller than the template disk. |
| `guest_net_timeout_minutes` | `5` | Wait for a routable guest IP before failing. |
| `vapp_property_names` | Ubuntu OVA names | vApp keys for `hostname`, `instance_id`, `user_data`; used only when the template has ISO vApp transport (OVF datasource), where a client CD-ROM is added too. |
| `enable_disk_uuid` | `false` | Sets `disk.EnableUUID=TRUE` on every VM. |
| `vm_extra_config` | `{}` | Extra vmx key/value pairs (advanced parameters); the module's `guestinfo.*` keys win on conflict. |
| `cloud_init_extra` | `{}` | Extra cloud-config merged (shallow) over the generated user-data. |
| `random_name_suffix` | `false` | Append a random suffix to VM names. |
| `run_id` | `""` | Written to the VM annotation as `RunId=<id>`. |
| `qa_infra_sha`, `arch` | `""` | Echoed into metadata. |
| `nodes` | 1 etcd+cp, 1 worker | Groups of `count`, `role`, optional `num_cpus`, `memory_mb`. `os` must be `linux`. Counts must be whole numbers >= 0, every group needs at least one role, and groups with `count > 0` need distinct role lists (names are `<roles>-<index>`). |

## Outputs

`cluster_nodes_json` (schema_version 2), `fqdn`, `kube_api_host`, `node_ips`.
`public_ip` and `private_ip` are both the guest IP. The first etcd node (else first cp) is named `master`.

## Tests

```bash
tofu -chdir=tofu/vsphere/modules/cluster_nodes init -backend=false
tofu -chdir=tofu/vsphere/modules/cluster_nodes test
```

The tests use a mocked provider; a live apply needs a vCenter and template.
