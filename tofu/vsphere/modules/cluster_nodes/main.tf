locals {
  temp_node_names = flatten([
    for node_group in var.nodes : [
      for i in range(node_group.count) : {
        name      = "${join("-", node_group.role)}-${i}"
        role      = node_group.role
        num_cpus  = node_group.num_cpus
        memory_mb = node_group.memory_mb
      }
    ]
  ])
  # Master = first etcd, else first cp (cp-only + external datastore). try() avoids index() errors.
  first_etcd_index   = try(index([for node in local.temp_node_names : contains(node.role, "etcd")], true), -1)
  first_cp_index     = try(index([for node in local.temp_node_names : contains(node.role, "cp")], true), -1)
  first_master_index = local.first_etcd_index >= 0 ? local.first_etcd_index : local.first_cp_index
  node_names = [
    for node in local.temp_node_names : {
      name      = node.name == local.temp_node_names[local.first_master_index].name ? "master" : node.name
      role      = node.role
      num_cpus  = node.num_cpus
      memory_mb = node.memory_mb
    }
  ]
  master_name = local.node_names[local.first_master_index].name

  name_suffix = var.random_name_suffix ? "-${random_string.name_suffix[0].result}" : ""
  vm_names    = { for node in local.node_names : node.name => "${var.vsphere_hostname_prefix}-${node.name}${local.name_suffix}" }

  ssh_public_key = trimspace(file(pathexpand(var.public_ssh_key)))

  user_data = {
    for node in local.node_names : node.name => "#cloud-config\n${yamlencode(merge(
      {
        users = [{
          name                = var.ssh_user
          sudo                = "ALL=(ALL) NOPASSWD:ALL"
          shell               = "/bin/bash"
          lock_passwd         = true
          ssh_authorized_keys = [local.ssh_public_key]
        }]
        preserve_hostname = false
        hostname          = local.vm_names[node.name]
      },
      var.cloud_init_extra
    ))}"
  }
  meta_data = {
    for node in local.node_names : node.name => yamlencode({
      "instance-id"    = local.vm_names[node.name]
      "local-hostname" = local.vm_names[node.name]
    })
  }

  vapp_iso = contains(data.vsphere_virtual_machine.template.vapp_transport, "iso")

  node_ip = { for name, vm in vsphere_virtual_machine.node : name => vm.default_ip_address }
}

provider "vsphere" {
  vsphere_server       = var.vsphere_server
  user                 = var.vsphere_user
  password             = var.vsphere_password
  allow_unverified_ssl = var.vsphere_allow_unverified_ssl
}

resource "random_string" "name_suffix" {
  count   = var.random_name_suffix ? 1 : 0
  length  = 6
  special = false
  upper   = false
}

data "vsphere_datacenter" "dc" {
  name = var.vsphere_datacenter
}

data "vsphere_compute_cluster" "cluster" {
  name          = var.vsphere_compute_cluster
  datacenter_id = data.vsphere_datacenter.dc.id
}

data "vsphere_datastore" "ds" {
  name          = var.vsphere_datastore
  datacenter_id = data.vsphere_datacenter.dc.id
}

data "vsphere_network" "net" {
  name          = var.vsphere_network
  datacenter_id = data.vsphere_datacenter.dc.id
}

data "vsphere_virtual_machine" "template" {
  name          = var.vsphere_template
  datacenter_id = data.vsphere_datacenter.dc.id
}

resource "vsphere_virtual_machine" "node" {
  for_each = { for node in local.node_names : node.name => node }

  name             = local.vm_names[each.key]
  resource_pool_id = data.vsphere_compute_cluster.cluster.resource_pool_id
  datastore_id     = data.vsphere_datastore.ds.id
  folder           = var.vsphere_folder != "" ? var.vsphere_folder : null
  annotation       = var.run_id != "" ? "RunId=${var.run_id}" : null

  num_cpus  = coalesce(each.value.num_cpus, var.num_cpus)
  memory    = coalesce(each.value.memory_mb, var.memory_mb)
  guest_id  = data.vsphere_virtual_machine.template.guest_id
  firmware  = var.vsphere_firmware
  scsi_type = data.vsphere_virtual_machine.template.scsi_type

  # Bounded wait: a VM without a routable guest IP fails the apply instead of hanging.
  wait_for_guest_net_routable = true
  wait_for_guest_net_timeout  = var.guest_net_timeout_minutes

  network_interface {
    network_id   = data.vsphere_network.net.id
    adapter_type = data.vsphere_virtual_machine.template.network_interface_types[0]
  }

  disk {
    label            = "disk0"
    size             = max(var.disk_size_gb, data.vsphere_virtual_machine.template.disks[0].size)
    thin_provisioned = data.vsphere_virtual_machine.template.disks[0].thin_provisioned
    eagerly_scrub    = data.vsphere_virtual_machine.template.disks[0].eagerly_scrub
  }

  # vApp properties delivered via ISO transport need a client CD-ROM on the clone.
  dynamic "cdrom" {
    for_each = local.vapp_iso ? [1] : []
    content {
      client_device = true
    }
  }

  # OVF-datasource templates ignore guestinfo, so deliver the same config as vApp properties.
  dynamic "vapp" {
    for_each = local.vapp_iso ? [1] : []
    content {
      properties = {
        (var.vapp_property_names.hostname)    = local.vm_names[each.key]
        (var.vapp_property_names.instance_id) = local.vm_names[each.key]
        (var.vapp_property_names.user_data)   = base64encode(local.user_data[each.key])
      }
    }
  }

  clone {
    template_uuid = data.vsphere_virtual_machine.template.id
  }

  enable_disk_uuid = var.enable_disk_uuid

  extra_config = merge(var.vm_extra_config, {
    "guestinfo.metadata"          = base64encode(local.meta_data[each.key])
    "guestinfo.metadata.encoding" = "base64"
    "guestinfo.userdata"          = base64encode(local.user_data[each.key])
    "guestinfo.userdata.encoding" = "base64"
  })
}
