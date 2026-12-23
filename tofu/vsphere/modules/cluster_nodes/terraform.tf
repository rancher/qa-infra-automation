terraform {
  # >= 1.9 allows cross-variable references in validation blocks.
  required_version = ">= 1.9.0"
  required_providers {
    vsphere = {
      source  = "vmware/vsphere"
      version = ">= 2.10.0, < 3.0.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.0.0"
    }
  }
}
