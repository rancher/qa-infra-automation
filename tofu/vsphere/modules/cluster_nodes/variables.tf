variable "vsphere_server" {
  description = "vCenter hostname or IP. When null the provider reads VSPHERE_SERVER."
  type        = string
  default     = null
}

variable "vsphere_user" {
  description = "vCenter user. When null the provider reads VSPHERE_USER."
  type        = string
  default     = null
}

variable "vsphere_password" {
  description = "vCenter password. When null the provider reads VSPHERE_PASSWORD."
  type        = string
  default     = null
  sensitive   = true
}

variable "vsphere_allow_unverified_ssl" {
  description = "Skip vCenter TLS verification. Only enable for lab vCenters with self-signed certificates."
  type        = bool
  default     = false
}

variable "vsphere_datacenter" {
  description = "Datacenter that holds the cluster, datastore, network and template."
  type        = string
}

variable "vsphere_compute_cluster" {
  description = "Compute cluster whose root resource pool hosts the VMs."
  type        = string
}

variable "vsphere_datastore" {
  description = "Datastore for the cloned VM disks."
  type        = string
}

variable "vsphere_network" {
  description = "Port group the VMs attach to. It must provide DHCP and be reachable by Ansible."
  type        = string
}

variable "vsphere_template" {
  description = "Name of the cloud-init enabled VM template to clone (VMware datasource, open-vm-tools installed)."
  type        = string
}

variable "vsphere_firmware" {
  description = "Firmware of the template (bios|efi). The template data source does not expose it and a clone must match."
  type        = string
  default     = "bios"
  validation {
    condition     = contains(["bios", "efi"], var.vsphere_firmware)
    error_message = "vsphere_firmware must be bios or efi."
  }
}

variable "vsphere_folder" {
  description = "Optional VM folder path (relative to the datacenter vm root). Empty places VMs in the root."
  type        = string
  default     = ""
}

variable "vsphere_hostname_prefix" {
  description = "Prefix for every VM name this module creates."
  type        = string
  validation {
    # VM names also become guest hostnames, so keep them one valid DNS label (63 chars max).
    condition = (
      can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.vsphere_hostname_prefix))
      && length(var.vsphere_hostname_prefix) + 1 + max(concat([6], [
        for ng in var.nodes : length(join("-", ng.role)) + 1 + length(tostring(max(ng.count - 1, 0)))
      ])...) + (var.random_name_suffix ? 7 : 0) <= 63
    )
    error_message = "vsphere_hostname_prefix must be lowercase alphanumerics and hyphens (not starting or ending with a hyphen) and short enough that the longest VM name (prefix, role names, highest node index and optional suffix) fits in 63 characters."
  }
}

variable "ssh_user" {
  description = "OS user created by cloud-init and used by Ansible."
  type        = string
}

variable "public_ssh_key" {
  description = "Path to the public key installed for ssh_user on every node."
  type        = string
}

variable "private_ssh_key" {
  description = "Absolute path to the private key Ansible uses. Echoed into cluster_nodes_json only."
  type        = string
  default     = ""
}

variable "fqdn" {
  description = "Optional pre-provisioned DNS name or external load balancer for the API. Empty falls back to the master IP."
  type        = string
  default     = ""
}

variable "num_cpus" {
  description = "Default vCPU count per node."
  type        = number
  default     = 4
  validation {
    condition     = var.num_cpus >= 1
    error_message = "num_cpus must be at least 1."
  }
}

variable "memory_mb" {
  description = "Default memory per node in MiB."
  type        = number
  default     = 8192
  validation {
    condition     = var.memory_mb >= 1024
    error_message = "memory_mb must be at least 1024."
  }
}

variable "disk_size_gb" {
  description = "Root disk size in GiB. 0 keeps the template size; smaller values than the template are raised to it."
  type        = number
  default     = 0
  validation {
    condition     = var.disk_size_gb >= 0
    error_message = "disk_size_gb must be 0 or greater."
  }
}

variable "guest_net_timeout_minutes" {
  description = "Minutes to wait for each VM to report a routable IP before failing."
  type        = number
  default     = 5
  validation {
    condition     = var.guest_net_timeout_minutes >= 1
    error_message = "guest_net_timeout_minutes must be at least 1."
  }
}

variable "vapp_property_names" {
  description = "vApp property keys the template defines for hostname, instance-id and user-data (Ubuntu OVA names by default). Only used when the template has ISO vApp transport."
  type = object({
    hostname    = optional(string, "hostname")
    instance_id = optional(string, "instance-id")
    user_data   = optional(string, "user-data")
  })
  default = {}
}

variable "enable_disk_uuid" {
  description = "Set disk.EnableUUID=TRUE on every VM (needed by the vSphere CSI/cloud provider to match disks)."
  type        = bool
  default     = false
}

variable "vm_extra_config" {
  description = "Additional advanced VM parameters (vmx key/value pairs). The module's own guestinfo.* keys always win."
  type        = map(string)
  default     = {}
}

variable "cloud_init_extra" {
  description = "Extra cloud-config merged over the module's user-data, as an HCL object (for example packages or runcmd)."
  type        = any
  default     = {}
}

variable "random_name_suffix" {
  description = "Append a random suffix to VM names to avoid collisions across concurrent runs."
  type        = bool
  default     = false
}

variable "run_id" {
  description = "Caller-owned identifier of this run, written to the VM annotation so cleanup can prove ownership. Empty disables it."
  type        = string
  default     = ""
}

variable "qa_infra_sha" {
  description = "Commit of this repository the caller pinned (echoed into cluster_nodes_json metadata)."
  type        = string
  default     = ""
}

variable "arch" {
  description = "CPU architecture of the template (amd64|arm64), echoed into cluster_nodes_json metadata. Informational only."
  type        = string
  default     = ""
  validation {
    condition     = contains(["", "amd64", "arm64"], var.arch)
    error_message = "arch must be empty, amd64 or arm64."
  }
}

variable "nodes" {
  description = "Node groups with count and roles. Linux only."
  type = list(object({
    count     = number
    role      = list(string)
    num_cpus  = optional(number)
    memory_mb = optional(number)
    os        = optional(string, "linux")
  }))
  default = [
    { role = ["etcd", "cp"], count = 1 },
    { role = ["worker"], count = 1 }
  ]
  validation {
    condition     = alltrue([for ng in var.nodes : ng.count >= 0 && ng.count == floor(ng.count)])
    error_message = "Every node group's count must be a non-negative whole number."
  }
  validation {
    condition     = alltrue([for ng in var.nodes : length(ng.role) > 0])
    error_message = "Every node group must list at least one role."
  }
  validation {
    # Names are role-list based (worker-0, worker-1...), so a repeated role list would collide.
    condition     = length(distinct([for ng in var.nodes : join("-", ng.role) if ng.count > 0])) == length([for ng in var.nodes : ng if ng.count > 0])
    error_message = "Each node group with count > 0 must have a unique role list; merge groups that share the same roles."
  }
  validation {
    condition     = anytrue([for ng in var.nodes : ng.count > 0 && contains(ng.role, "cp")])
    error_message = "At least one node group must include the \"cp\" role with count > 0."
  }
  validation {
    condition     = alltrue([for ng in var.nodes : ng.os == "linux"])
    error_message = "Windows nodes are not yet supported on vSphere; every node group's \"os\" must be \"linux\"."
  }
  validation {
    condition     = alltrue([for ng in var.nodes : alltrue([for r in ng.role : contains(["etcd", "cp", "worker"], r)])])
    error_message = "Node roles must be among etcd, cp and worker."
  }
}
