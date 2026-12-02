mock_provider "vsphere" {
  mock_data "vsphere_virtual_machine" {
    defaults = {
      guest_id                = "ubuntu64Guest"
      scsi_type               = "pvscsi"
      network_interface_types = ["vmxnet3"]
      disks = [{
        label            = "disk0"
        unit_number      = 0
        size             = 40
        thin_provisioned = true
        eagerly_scrub    = false
      }]
    }
  }
  mock_resource "vsphere_virtual_machine" {
    defaults = {
      default_ip_address = "192.0.2.10"
      uuid               = "4200aaaa-0000-0000-0000-000000000001"
    }
  }
}

mock_provider "random" {}

variables {
  vsphere_datacenter      = "dc1"
  vsphere_compute_cluster = "cluster1"
  vsphere_datastore       = "ds1"
  vsphere_network         = "VM Network"
  vsphere_template        = "ubuntu-2404-cloudinit"
  vsphere_hostname_prefix = "unit"
  ssh_user                = "ubuntu"
  # Pin everything the assertions depend on so a local terraform.tfvars cannot leak in.
  fqdn                = ""
  run_id              = ""
  arch                = ""
  num_cpus            = 4
  memory_mb           = 8192
  disk_size_gb        = 0
  random_name_suffix  = false
  enable_disk_uuid    = false
  vm_extra_config     = {}
  cloud_init_extra    = {}
  vapp_property_names = {}
  vsphere_folder      = ""
  public_ssh_key      = "tests/fixtures/id_ed25519.pub"
  private_ssh_key     = "/tmp/id_ed25519"
  nodes = [
    { count = 1, role = ["etcd", "cp"] },
    { count = 2, role = ["worker"], num_cpus = 8, memory_mb = 16384 },
  ]
}

run "master_named_first_etcd_and_json_shape" {
  command = apply

  assert {
    condition     = contains(keys(vsphere_virtual_machine.node), "master") && contains(keys(vsphere_virtual_machine.node), "worker-0") && contains(keys(vsphere_virtual_machine.node), "worker-1")
    error_message = "First etcd node must be named master; workers numbered per group."
  }
  assert {
    condition     = jsondecode(output.cluster_nodes_json).type == "cluster_nodes" && jsondecode(output.cluster_nodes_json).nodes[0].name == "master"
    error_message = "cluster_nodes_json must have type cluster_nodes with master first."
  }
  assert {
    condition = (
      jsondecode(output.cluster_nodes_json).metadata.ssh_user == "ubuntu"
      && jsondecode(output.cluster_nodes_json).metadata.schema_version == 2
      && jsondecode(output.cluster_nodes_json).nodes[0].public_ip == "192.0.2.10"
      && jsondecode(output.cluster_nodes_json).nodes[0].private_ip == "192.0.2.10"
      && jsondecode(output.cluster_nodes_json).nodes[0].os == "linux"
    )
    error_message = "Metadata and per-node IP/os fields do not match the provider contract."
  }
}

run "fqdn_falls_back_to_master_ip" {
  command = apply

  assert {
    condition     = output.fqdn == "192.0.2.10" && jsondecode(output.cluster_nodes_json).metadata.fqdn == "192.0.2.10"
    error_message = "fqdn must default to the master IP."
  }
}

run "fqdn_override" {
  command = apply
  variables {
    fqdn = "rancher.example.invalid"
  }

  assert {
    condition     = jsondecode(output.cluster_nodes_json).metadata.fqdn == "rancher.example.invalid" && jsondecode(output.cluster_nodes_json).metadata.kube_api_host == "192.0.2.10"
    error_message = "var.fqdn must override fqdn but not kube_api_host."
  }
}

run "cp_only_topology_master_falls_back_to_cp" {
  command = apply
  variables {
    nodes = [
      { count = 2, role = ["cp"] },
      { count = 1, role = ["worker"] },
    ]
  }

  assert {
    condition     = jsondecode(output.cluster_nodes_json).nodes[0].name == "master" && jsondecode(output.cluster_nodes_json).nodes[0].roles[0] == "cp" && contains(keys(vsphere_virtual_machine.node), "cp-1")
    error_message = "With no etcd node the first cp node must become master."
  }
}

run "per_group_sizing_override" {
  command = plan

  assert {
    condition     = vsphere_virtual_machine.node["master"].num_cpus == 4 && vsphere_virtual_machine.node["master"].memory == 8192
    error_message = "Groups without overrides use the module defaults."
  }
  assert {
    condition     = vsphere_virtual_machine.node["worker-0"].num_cpus == 8 && vsphere_virtual_machine.node["worker-0"].memory == 16384
    error_message = "Per-group num_cpus and memory_mb must override the defaults."
  }
}

run "disk_size_never_shrinks_template" {
  command = plan
  variables {
    disk_size_gb = 10
  }

  assert {
    condition     = one(vsphere_virtual_machine.node["master"].disk).size == 40
    error_message = "A disk_size_gb below the template disk must keep the template size."
  }
}

run "cloud_init_carries_key_and_hostname" {
  command = plan

  assert {
    condition     = yamldecode(base64decode(vsphere_virtual_machine.node["master"].extra_config["guestinfo.userdata"])).users[0].ssh_authorized_keys[0] == trimspace(file("tests/fixtures/id_ed25519.pub"))
    error_message = "user-data must install the public key."
  }
  assert {
    condition     = strcontains(base64decode(vsphere_virtual_machine.node["master"].extra_config["guestinfo.metadata"]), "unit-master")
    error_message = "meta-data must set the VM hostname."
  }
}

run "run_id_sets_annotation" {
  command = plan
  variables {
    run_id = "job-42"
  }

  assert {
    condition     = vsphere_virtual_machine.node["master"].annotation == "RunId=job-42"
    error_message = "run_id must be written to the VM annotation."
  }
}

run "rejects_no_cp_group" {
  command = plan
  variables {
    nodes = [{ count = 1, role = ["worker"] }]
  }
  expect_failures = [var.nodes]
}

run "rejects_windows" {
  command = plan
  variables {
    nodes = [
      { count = 1, role = ["etcd", "cp"] },
      { count = 1, role = ["worker"], os = "windows" },
    ]
  }
  expect_failures = [var.nodes]
}

run "rejects_bad_arch" {
  command = plan
  variables {
    arch = "ppc64"
  }
  expect_failures = [var.arch]
}

run "rejects_long_hostname_prefix" {
  command = plan
  variables {
    vsphere_hostname_prefix = "this-prefix-is-far-too-long-to-fit-in-a-dns-label-after-node-names-are-added"
  }
  expect_failures = [var.vsphere_hostname_prefix]
}

run "no_cdrom_without_iso_vapp_transport" {
  command = plan

  assert {
    condition     = length(vsphere_virtual_machine.node["master"].cdrom) == 0
    error_message = "A template without ISO vApp transport must not get a CD-ROM."
  }
  assert {
    condition     = length(vsphere_virtual_machine.node["master"].vapp) == 0
    error_message = "A template without ISO vApp transport must not get vApp properties."
  }
}

run "client_cdrom_for_iso_vapp_transport" {
  command = plan
  override_data {
    target = data.vsphere_virtual_machine.template
    values = {
      guest_id                = "ubuntu64Guest"
      scsi_type               = "pvscsi"
      network_interface_types = ["vmxnet3"]
      vapp_transport          = ["iso"]
      disks = [{
        label            = "disk0"
        unit_number      = 0
        size             = 40
        thin_provisioned = true
        eagerly_scrub    = false
      }]
    }
  }

  assert {
    condition     = one(vsphere_virtual_machine.node["master"].cdrom).client_device == true
    error_message = "A template with ISO vApp transport needs a client CD-ROM on every clone."
  }
  assert {
    condition     = one(vsphere_virtual_machine.node["master"].vapp).properties["hostname"] == "unit-master" && one(vsphere_virtual_machine.node["worker-0"].vapp).properties["hostname"] == "unit-worker-0"
    error_message = "Each clone must get its own hostname through vApp properties."
  }
  assert {
    condition     = yamldecode(base64decode(one(vsphere_virtual_machine.node["master"].vapp).properties["user-data"])).users[0].name == "ubuntu"
    error_message = "vApp user-data must carry the same cloud-config as guestinfo."
  }
}

run "disk_uuid_and_extra_config" {
  command = plan
  variables {
    enable_disk_uuid = true
    vm_extra_config = {
      "isolation.tools.copy.disable" = "FALSE"
      "guestinfo.userdata"           = "ignored"
    }
  }

  assert {
    condition     = vsphere_virtual_machine.node["master"].enable_disk_uuid == true && vsphere_virtual_machine.node["worker-0"].enable_disk_uuid == true
    error_message = "enable_disk_uuid must apply to every VM."
  }
  assert {
    condition     = vsphere_virtual_machine.node["master"].extra_config["isolation.tools.copy.disable"] == "FALSE" && vsphere_virtual_machine.node["master"].extra_config["guestinfo.userdata"] != "ignored"
    error_message = "vm_extra_config must be passed through without overriding the guestinfo keys."
  }
}

run "rejects_duplicate_role_groups" {
  command = plan
  variables {
    nodes = [
      { count = 1, role = ["etcd", "cp"] },
      { count = 1, role = ["worker"] },
      { count = 1, role = ["worker"], num_cpus = 8 },
    ]
  }
  expect_failures = [var.nodes]
}

run "rejects_empty_role_list" {
  command = plan
  variables {
    nodes = [
      { count = 1, role = ["etcd", "cp"] },
      { count = 1, role = [] },
    ]
  }
  expect_failures = [var.nodes]
}

run "rejects_negative_count" {
  command = plan
  variables {
    nodes = [
      { count = 1, role = ["etcd", "cp"] },
      { count = -1, role = ["worker"] },
    ]
  }
  expect_failures = [var.nodes]
}

run "rejects_fractional_count" {
  command = plan
  variables {
    nodes = [
      { count = 1, role = ["etcd", "cp"] },
      { count = 1.5, role = ["worker"] },
    ]
  }
  expect_failures = [var.nodes]
}

run "rejects_hostname_too_long_for_large_count" {
  command = plan
  variables {
    # 45-char prefix fits the old fixed "-99" reserve but not a 3-digit index on the longest role name.
    vsphere_hostname_prefix = "abcdefghij-abcdefghij-abcdefghij-abcdefghij-a"
    nodes = [
      { count = 1000, role = ["etcd", "cp", "worker"] },
    ]
  }
  expect_failures = [var.vsphere_hostname_prefix]
}

run "accepts_count_zero_duplicate_role_group" {
  command = plan
  variables {
    nodes = [
      { count = 1, role = ["etcd", "cp"] },
      { count = 0, role = ["worker"] },
      { count = 2, role = ["worker"] },
    ]
  }
}
