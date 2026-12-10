# Makefile for QA Infrastructure Automation
# Supports multiple Kubernetes distributions, environments, and cloud providers

# ============================================================================
# CONFIGURATION
# ============================================================================

SHELL := /bin/bash
.DEFAULT_GOAL := help

# Configurable parameters (override with: make <target> DISTRO=k3s ENV=default WORKSPACE=myworkspace)
DISTRO       ?= rke2
ENV          ?= default
PROVIDER     ?= aws
WORKSPACE     ?= default
# S3 state key folder (backend-s3 default); the distros airgap flow overrides it to stay apart from Rancher airgap.
STATE_NAME    ?= $(ENV)
# Target inventory group for airgap cluster installs (e.g. rancher, downstream).
# Leave empty to use each playbook's default (rancher).
TARGET_GROUP  ?=
# Set AUTO_APPROVE=yes to skip interactive confirmation prompts (for CI use)
AUTO_APPROVE  ?= no
# Set OFFLINE=1 to require pinned Ansible collections to be pre-installed;
# check-collections then fails instead of auto-installing from galaxy
OFFLINE       ?= no
# Opt-in: include the standalone ui-plugin-mirror step in `all`/`setup-from-infra`
# and set enable_ui_plugin_mirror=true for every ansible invocation (airgap
# only, incl. airgap-downstream, which has no standalone mirror step). Default
# off so ordinary airgap runs are unaffected.
ENABLE_UI_PLUGIN_MIRROR ?= no
ifeq ($(ENV),airgap)
ifeq ($(ENABLE_UI_PLUGIN_MIRROR),yes)
UI_PLUGIN_MIRROR_TARGET := ui-plugin-mirror
UI_PLUGIN_MIRROR_ANSIBLE_VAR := enable_ui_plugin_mirror=true
else
UI_PLUGIN_MIRROR_TARGET :=
UI_PLUGIN_MIRROR_ANSIBLE_VAR :=
endif
else
UI_PLUGIN_MIRROR_TARGET :=
UI_PLUGIN_MIRROR_ANSIBLE_VAR :=
endif
# Opt-in: include the standalone charts-mirror step in `all`/`setup-from-infra`
# and set enable_charts_mirror=true for every ansible invocation (airgap +
# RKE2 only — k3s has no airgap env, so the gate would point at a nonexistent
# playbook; incl. airgap-downstream, whose downstream catalog-repoint block is
# otherwise disabled even though the run stood the mirror up). Default off so
# ordinary airgap runs are unaffected.
ENABLE_CHARTS_MIRROR ?= no
ifeq ($(ENV),airgap)
ifeq ($(DISTRO),rke2)
ifeq ($(ENABLE_CHARTS_MIRROR),yes)
CHARTS_MIRROR_TARGET := charts-mirror
CHARTS_MIRROR_ANSIBLE_VAR := enable_charts_mirror=true
else
CHARTS_MIRROR_TARGET :=
CHARTS_MIRROR_ANSIBLE_VAR :=
endif
else
CHARTS_MIRROR_TARGET :=
CHARTS_MIRROR_ANSIBLE_VAR :=
endif
else
CHARTS_MIRROR_TARGET :=
CHARTS_MIRROR_ANSIBLE_VAR :=
endif


# Downstream cluster via the Rancher API (tofu/rancher/cluster).
# Your downstream cluster vars (kubernetes_version, machine_pools,
# cloud_provider, node_config, ...). Defaults to the in-repo sample; copy and
# edit it per environment, then override with DOWNSTREAM_TFVARS=<path>.
DOWNSTREAM_TFVARS ?= tofu/rancher/cluster/vars.tfvars
# fqdn + api_key written by the Rancher install. Override if your Rancher
# outputs live elsewhere.
RANCHER_TFVARS    ?= ansible/rancher/default-ha/generated.tfvars

# ENV=airgap AIRGAP_WORKFLOW=distros opts into K3s/RKE2 offline installs.
# The Rancher flow remains the default; see docs/guides/airgap-cluster-nodes.md.
AIRGAP_WORKFLOW ?=

# Derived paths
ANSIBLE_DIR := ansible/$(DISTRO)/$(ENV)
GROUP_VARS  := $(ANSIBLE_DIR)/inventory/group_vars/all.yml
INVENTORY   := $(ANSIBLE_DIR)/inventory/inventory.yml

# Environment-specific paths
ifeq ($(ENV)/$(AIRGAP_WORKFLOW),airgap/distros)
# Reject unsupported entrypoints before their prerequisites can provision or bootstrap hosts.
ifneq ($(filter cluster bootstrap-python all setup-from-infra airgap-downstream,$(MAKECMDGOALS)),)
$(error ENV=airgap AIRGAP_WORKFLOW=distros: use infra-up and the direct Ansible workflow in docs/guides/airgap-cluster-nodes.md)
endif
STATE_NAME          := airgap-distros
ANSIBLE_DIR         := ansible/airgap
GROUP_VARS          := $(ANSIBLE_DIR)/inventory/group_vars/all.yml
INVENTORY           := $(ANSIBLE_DIR)/inventory/inventory.yml
TOFU_DIR            := tofu/$(PROVIDER)/modules/cluster_nodes
CLUSTER_PLAYBOOK    := $(ANSIBLE_DIR)/airgap-playbook.yml
RANCHER_PLAYBOOK    :=
DOWNSTREAM_PLAYBOOK :=
REGISTRY_TARGET     :=
# generate_inventory.py has no bastion/ProxyCommand layout: the inventory is hand-written
# from cluster_nodes_json (docs/guides/airgap-cluster-nodes.md); DTF renders it itself.
GENERATE_INVENTORY  := echo "" && echo "Infrastructure created. Write $(INVENTORY) from 'tofu output -raw cluster_nodes_json' (bastion + ProxyCommand), then use the ansible-playbook command in docs/guides/airgap-cluster-nodes.md."
else ifeq ($(ENV),default)
TOFU_DIR         := tofu/$(PROVIDER)/modules/cluster_nodes
CLUSTER_PLAYBOOK := $(ANSIBLE_DIR)/$(DISTRO)-playbook.yml
RANCHER_PLAYBOOK := ansible/rancher/default-ha/rancher-playbook.yml
REGISTRY_TARGET  :=
else ifeq ($(ENV),airgap)
TOFU_DIR            := tofu/$(PROVIDER)/modules/$(ENV)
CLUSTER_PLAYBOOK    := $(ANSIBLE_DIR)/playbooks/deploy/$(DISTRO)-tarball-playbook.yml
RANCHER_PLAYBOOK    := ansible/$(DISTRO)/shared/playbooks/deploy/rancher-helm-deploy-playbook.yml
DOWNSTREAM_PLAYBOOK := $(ANSIBLE_DIR)/playbooks/deploy/add-downstream-cluster.yml
REGISTRY_TARGET     := registry
else ifeq ($(ENV),dualstack)
TOFU_DIR         := tofu/$(PROVIDER)/modules/$(ENV)
# tfvars still override this default.
export TF_VAR_enable_ipv6 ?= true
CLUSTER_PLAYBOOK := $(ANSIBLE_DIR)/$(DISTRO)-playbook-$(ENV).yml
RANCHER_PLAYBOOK :=
REGISTRY_TARGET  :=
else ifeq ($(ENV),ipv6)
TOFU_DIR         := tofu/$(PROVIDER)/modules/$(ENV)
# Module defaults are dual-stack; tfvars still override these.
export TF_VAR_enable_public_ip ?= false
export TF_VAR_enable_ipv6 ?= true
CLUSTER_PLAYBOOK := $(ANSIBLE_DIR)/$(DISTRO)-playbook-$(ENV).yml
RANCHER_PLAYBOOK :=
REGISTRY_TARGET  :=
else
TOFU_DIR         := tofu/$(PROVIDER)/modules/$(ENV)
CLUSTER_PLAYBOOK := $(ANSIBLE_DIR)/playbooks/deploy/$(DISTRO)-install-playbook.yml
RANCHER_PLAYBOOK := ansible/$(DISTRO)/shared/playbooks/deploy/rancher-helm-deploy-playbook.yml
REGISTRY_TARGET  :=
endif

# Inventory generation step of infra-up (the distros airgap opt-in overrides it above).
GENERATE_INVENTORY ?= python3 scripts/generate_inventory.py \
		--input /tmp/tofu-nodes-$(DISTRO)-$(ENV).json \
		--distro $(DISTRO) \
		--env $(ENV) \
		--schema ansible/_inventory-schema.yaml \
		--output-dir $(ANSIBLE_DIR)/inventory \
	&& { [ -f "$(INVENTORY)" ] && echo "" && echo "Infrastructure created. Inventory generated at $(INVENTORY)" || { echo "Error: Inventory generation failed" && exit 1; }; }

# Extra --extra-vars for selecting a target inventory group (airgap multi-cluster).
# Applies to targets that install on a node group (cluster, downstream).
ifdef TARGET_GROUP
TARGET_EXTRA_VARS := --extra-vars "target=$(TARGET_GROUP)"
else
TARGET_EXTRA_VARS :=
endif

# Kubeconfig written by the cluster role; rancher needs to know where it is.
KUBECONFIG_FILE := $(CURDIR)/$(ANSIBLE_DIR)/kubeconfig.yaml

# Tofu module that calls the Rancher API to create a managed downstream cluster.
# Separate from TOFU_DIR, which is the raw-VM infrastructure module.
DOWNSTREAM_TOFU_DIR := tofu/rancher/cluster

# Ansible settings
export ANSIBLE_HOST_KEY_CHECKING := False

# Validate configuration
VALID_DISTROS   := rke2 k3s
VALID_ENVS      := airgap default proxy dualstack ipv6
VALID_PROVIDERS := aws gcp harvester

# Environments that have no Rancher deploy step yet (empty RANCHER_PLAYBOOK).
RANCHERLESS_ENVS := dualstack ipv6

# dualstack/ipv6 exist only for rke2 on aws; fail here rather than deep inside
# a target with a missing-file error.
ifneq ($(filter $(ENV),$(RANCHERLESS_ENVS)),)
ifeq ($(DISTRO),k3s)
$(error DISTRO=k3s is not supported with ENV=$(ENV): ansible/k3s/$(ENV) has no playbooks yet. Use DISTRO=rke2.)
endif
ifneq ($(PROVIDER),aws)
$(error PROVIDER=$(PROVIDER) is not supported with ENV=$(ENV): only tofu/aws/modules/$(ENV) exists. Use PROVIDER=aws.)
endif
endif

# ============================================================================
# HELP
# ============================================================================

.PHONY: help
help: ## Show this help message
	@echo ""
	@echo "QA Infrastructure Automation"
	@echo "============================="
	@echo ""
	@echo "Current Configuration:"
	@echo "  DISTRO   = $(DISTRO)      (options: rke2, k3s)"
	@echo "  ENV      = $(ENV)     (options: airgap, default, proxy, dualstack, ipv6)"
	@echo "  PROVIDER = $(PROVIDER)       (options: aws, gcp, harvester)"
	@echo "  WORKSPACE = $(WORKSPACE)    (tofu workspace name)"
	@echo "  TARGET_GROUP = $(if $(TARGET_GROUP),$(TARGET_GROUP),<unset>)  (airgap node group, e.g. rancher/downstream; required for 'downstream')"
	@echo ""
	@echo "Override with: make <target> DISTRO=k3s ENV=default PROVIDER=aws WORKSPACE=myworkspace"
	@echo "At the moment this only supports rke2, default/airgap/dualstack/ipv6, and aws"
	@echo ""
	@echo "NETWORKING MODES (rke2 + aws only):"
	@echo "  ENV=dualstack   IPv4 + IPv6 on every node (tofu/aws/modules/dualstack)"
	@echo "  ENV=ipv6        IPv6-only cluster nodes behind an IPv4+IPv6 bastion (tofu/aws/modules/ipv6)"
	@echo "  Both skip the Rancher deploy step; 'make all' runs infra-up + cluster only."
	@echo ""
	@echo "Quick Start:"
	@echo "  1. Configure $(TOFU_DIR)/terraform.tfvars"
	@echo "  2. Run: make infra-up"
	@echo "  3. Configure $(GROUP_VARS) if needed"
	@echo "  4. Run: make cluster"
	@echo "  5. Run: make registry    (for airgap environments)"
	@echo "  6. Run: make rancher"
	@echo ""
	@echo "Note: If not using 'make infra-up', create inventory manually:"
	@echo "  cp $(ANSIBLE_DIR)/inventory/inventory.yml.template $(INVENTORY)"
	@echo "  cp $(ANSIBLE_DIR)/inventory/group_vars/all.yml.template $(GROUP_VARS)"
	@echo ""
	@echo "BACKEND MANAGEMENT:"
	@echo "  backend-s3          Configure S3 backend (BUCKET= REGION= required; KEY= optional)"
	@echo "  backend-local       Configure local backend (optional: PATH=)"
	@echo "  backend-init        Run tofu init in current module"
	@echo ""
	@echo "WORKSPACE MANAGEMENT:"
	@echo "  workspace-list      List all workspaces"
	@echo "  workspace-show      Show current workspace"
	@echo "  workspace-select    Select workspace interactively or use WORKSPACE=name"
	@echo "  workspace-inspect   Show detailed info about current workspace"
	@echo "  workspace-new       Create new workspace interactively or use WORKSPACE=name"
	@echo "  workspace-delete    Delete workspace interactively or use WORKSPACE=name)"
	@echo ""
	@echo "INFRASTRUCTURE (Tofu):"
	@echo "  infra-init          Initialize Tofu (downloads providers)"
	@echo "  infra-plan          Plan infrastructure changes"
	@echo "  infra-up            Create infrastructure (generates inventory)"
	@echo "  infra-down          Destroy infrastructure for current DISTRO/ENV/PROVIDER/WORKSPACE"
	@echo "  infra-output        Show Tofu outputs"
	@echo "  infra-ls            List ALL active infrastructure across every module/workspace"
	@echo "  infra-scan          Detailed scan of all infrastructure with resource counts"
	@echo "  infra-nuke          Destroy ALL active infrastructure (end-of-day cleanup)"
	@echo "  infra-ls-remote     List remote (S3-backed) workspaces with resources (current module)"
	@echo "  infra-nuke-remote   Destroy all remote (S3-backed) workspaces for the current module"
	@echo "  infra-empty-folders Remove empty workspace folders (0-resource states) from the current module's bucket"
	@echo "  infra-stale-folders  Remove STALE workspace folders (resources gone in AWS) — verified against AWS"
	@echo "  infra-empty-buckets Remove EMPTY S3 buckets (0 objects) account-wide; scope with NUKE_FILTER"
	@echo ""
	@echo "CLUSTER (Ansible):"
	@echo "  cluster             Install Kubernetes cluster"
	@echo "  agents              Setup additional agent nodes"
	@echo "  registry            Configure private registry on cluster nodes"
	@echo "  rancher             Deploy Rancher to cluster"
	@echo "  downstream          Register an airgap cluster into Rancher (requires ENV=airgap and TARGET_GROUP=downstream)"
	@echo ""
	@echo "RANCHER DOWNSTREAM CLUSTER (TOFU - managed by the Rancher API):"
	@echo "  downstream-tofu          Create/apply a Rancher-managed downstream cluster (DOWNSTREAM_TFVARS=... optional, defaults to tofu/rancher/cluster/vars.tfvars)"
	@echo "  downstream-tofu-plan     Plan downstream cluster changes"
	@echo "  downstream-tofu-destroy  Destroy the downstream cluster (AUTO_APPROVE=yes to skip prompt)"
	@echo "  downstream-tofu-output   Show downstream cluster tofu outputs"
	@echo "  upgrade-cluster     Upgrade Kubernetes cluster"
	@echo "  kubectl-setup       Setup kubectl access on bastion"
	@echo "  ui-plugin-mirror   Mirror ui-plugin-charts on the bastion (airgap UI extension installs)"
	@echo "  charts-mirror      Mirror rancher-charts on the bastion (airgap catalog installs)"
	@echo ""
	@echo "UTILITIES:"
	@echo "  status              Show cluster status"
	@echo "  images              List all container images and tags running in the cluster"
	@echo "  images-digests      List pulled image digests (true versions behind mutable tags)"
	@echo "  rancher-info        Display Rancher login information (URL, admin password, API token)"
	@echo "  test-ssh            Test SSH connectivity to all nodes"
	@echo "  ssh-bastion         SSH to bastion host"
	@echo "  ping                Ping all hosts"
	@echo "  validate            Validate configuration and prerequisites"
	@echo "  test-tofu-cluster-nodes  Validate/test the AWS cluster_nodes module offline (no AWS resources)"
	@echo "  verify              Verify supply chain integrity"
	@echo "  clean               Clean local temporary files"
	@echo ""
	@echo "COMBINED WORKFLOWS:"
	@echo "  all                 Full setup: infrastructure + cluster + Rancher"
	@echo "  setup-from-infra    Setup cluster + Rancher (infra already exists)"
	@echo "  airgap-downstream   Airgap: downstream+ rancher RKE2, Rancher, then register downstream"
	@echo ""
	@echo "EXAMPLES:"
	@echo "  make infra-nuke-remote                      # destroy all S3-backed workspaces (current module)"
	@echo "  make infra-empty-folders NUKE_FILTER='dnew'      # list YOUR empty workspace folders"
	@echo "  make infra-stale-folders                         # find stale state (infra gone in AWS)"
	@echo "  make infra-empty-buckets DELETE=yes NUKE_FILTER='dnew-'  # delete YOUR empty state buckets"
	@echo "  make all                                    # RKE2 default on AWS (default)"
	@echo "  make all ENV=airgap                         # RKE2 airgap on AWS"
	@echo "  make airgap-downstream ENV=airgap           # Airgap Rancher + downstream cluster"
	@echo "  make downstream-tofu DOWNSTREAM_TFVARS=tofu/rancher/cluster/vars.tfvars  # Rancher-managed downstream cluster"
	@echo "  make all DISTRO=k3s                         # K3s default on AWS"
	@echo "  make cluster ENV=airgap                     # Just RKE2 airgap cluster"
	@echo "  make status                                 # Check current cluster"
	@echo ""
	@echo "Backend Configuration:"
	@echo "  make backend-s3 BUCKET=my-bucket REGION=us-east-1   # KEY optional, defaults to <PROVIDER>/<ENV>/terraform.tfstate (airgap-distros with AIRGAP_WORKFLOW=distros)"
	@echo "  make backend-local PATH=terraform.tfstate"
	@echo ""
	@echo "Workspace Examples:"
	@echo "  make workspace-list                          # List all workspaces"
	@echo "  make workspace-show                          # Show current workspace"
	@echo "  make workspace-select                        # Interactive selection menu"
	@echo "  make workspace-select WORKSPACE=my-test      # Direct selection"
	@echo "  make workspace-inspect                       # Show workspace details"
	@echo "  make workspace-new                            # Create workspace interactively"
	@echo "  make workspace-new WORKSPACE=my-test          # Create workspace directly"
	@echo "  make infra-up WORKSPACE=my-test               # Deploy to workspace"
	@echo "  make infra-down WORKSPACE=my-test             # Destroy workspace resources"
	@echo "  make workspace-delete                         # Delete workspace interactively"
	@echo "  make workspace-delete WORKSPACE=my-test       # Delete workspace directly"
	@echo ""
	@echo "Infrastructure Discovery:"
	@echo "  make infra-ls                                # List all active infrastructure"
	@echo "  make infra-scan                              # Detailed scan with resource counts"
	@echo ""

# ============================================================================
# VALIDATION
# ============================================================================

.PHONY: test-tofu-cluster-nodes
test-tofu-cluster-nodes: ## Validate/test AWS cluster_nodes without AWS resources
	bash scripts/test-tofu-cluster-nodes.sh

.PHONY: validate
validate: check-prereqs check-collections check-config ## Validate configuration and prerequisites
	@echo "Validation complete"

.PHONY: check-prereqs
check-prereqs: ## Check all prerequisites are installed
	@echo "Checking prerequisites..."
	@command -v tofu >/dev/null 2>&1 || { echo "Error: tofu is not installed"; exit 1; }
	@command -v ansible >/dev/null 2>&1 || { echo "Error: ansible is not installed"; exit 1; }
	@command -v ansible-playbook >/dev/null 2>&1 || { echo "Error: ansible-playbook is not installed"; exit 1; }
	@python3 -c "import yaml" 2>/dev/null || { echo "Installing Python dependencies..."; if [ -n "$$VIRTUAL_ENV" ]; then pip3 install -r requirements.txt; else pip3 install --user -r requirements.txt; fi; }
	@echo "All prerequisites found"

.PHONY: collections
collections: ## Install pinned Ansible collections
	ansible-galaxy collection install -r requirements.yml

.PHONY: check-collections
check-collections: ## Ensure installed Ansible collections match requirements.yml pins (auto-installs drift unless OFFLINE=1)
	@if python3 scripts/check_collections.py; then \
		exit 0; \
	elif [ "$(OFFLINE)" = "1" ]; then \
		echo "Error: OFFLINE=1 set; install pinned collections into the image or run 'make collections' in a networked environment."; \
		exit 1; \
	else \
		echo "Installing pinned Ansible collections from requirements.yml..."; \
		ansible-galaxy collection install -r requirements.yml && python3 scripts/check_collections.py; \
	fi

.PHONY: check-config
check-config: ## Validate configuration parameters
	@echo "Validating configuration..."
	@echo "  DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER)"
	@if [ ! -d "$(ANSIBLE_DIR)" ]; then \
		echo "Error: Ansible directory not found: $(ANSIBLE_DIR)"; \
		echo "This DISTRO/ENV combination may not be implemented yet"; \
		exit 1; \
	fi
	@if [ ! -d "$(TOFU_DIR)" ]; then \
		echo "Warning: Tofu directory not found: $(TOFU_DIR)"; \
		echo "Infrastructure provisioning may not be available for this configuration"; \
	fi
	@echo "Configuration valid"

# check-inventory gates every ansible-invoking target, so verifying the pinned
# collections here guarantees plays never run against drifted bundles.
.PHONY: check-inventory
check-inventory: check-collections ## Verify inventory exists and is not stale
	@if [ ! -f "$(INVENTORY)" ]; then \
		echo "Error: Inventory file not found at $(INVENTORY)"; \
		echo "Run 'make infra-up' first to generate inventory"; \
		exit 1; \
	fi
	@if [ -f "$(ANSIBLE_DIR)/inventory/.inventory-manifest.json" ]; then \
		python3 scripts/verify_inventory.py --manifest $(ANSIBLE_DIR)/inventory/.inventory-manifest.json; \
	fi

.PHONY: check-tofu-dir
check-tofu-dir:
	@if [ ! -d "$(TOFU_DIR)" ]; then \
		echo "Error: Tofu directory not found: $(TOFU_DIR)"; \
		echo "This PROVIDER/ENV combination may not be implemented yet"; \
		exit 1; \
	fi
	@if [ ! -f "$(TOFU_DIR)/terraform.tfvars" ]; then \
		echo "Error: terraform.tfvars not found at $(TOFU_DIR)/terraform.tfvars"; \
		exit 1; \
	fi

# ============================================================================
# BACKEND MANAGEMENT
# ============================================================================

.PHONY: backend-s3
backend-s3: ## Configure S3 backend (BUCKET= REGION= required; KEY= optional, defaults to <PROVIDER>/<ENV>/terraform.tfstate)
	@if [ -z "$(BUCKET)" ] || [ -z "$(REGION)" ]; then \
		echo "Error: BUCKET and REGION are required"; \
		echo "Usage: make backend-s3 BUCKET=my-bucket REGION=us-east-1 [KEY=<provider>/<env>/terraform.tfstate] [DYNAMODB_TABLE=table] [ENCRYPT=true]"; \
		echo "  KEY is optional; if omitted it defaults to $(PROVIDER)/$(STATE_NAME)/terraform.tfstate so each ENV gets isolated state."; \
		exit 1; \
	fi
	@key="$(if $(KEY),$(KEY),$(PROVIDER)/$(STATE_NAME)/terraform.tfstate)"; \
	echo "Configuring S3 backend for $(TOFU_DIR) with key '$$key' ..."; \
	cd $(TOFU_DIR) && $(CURDIR)/tofu/scripts/init-backend.sh s3 --bucket "$(BUCKET)" --key "$$key" --region "$(REGION)" $(if $(DYNAMODB_TABLE),--dynamodb-table "$(DYNAMODB_TABLE)") $(if $(ENCRYPT),--encrypt "$(ENCRYPT)")

.PHONY: backend-local
backend-local: ## Configure local backend for current module (use STATE_PATH=terraform.tfstate)
	@echo "Configuring local backend for $(TOFU_DIR)..."
	@(cd $(TOFU_DIR) && $(CURDIR)/tofu/scripts/init-backend.sh local $(if $(STATE_PATH),--path "$(STATE_PATH)"))

.PHONY: backend-init
backend-init: ## Run tofu init in current module (for manual backend configuration)
	@echo "Initializing Tofu for $(TOFU_DIR)..."
	cd $(TOFU_DIR) && tofu init

# ============================================================================
# WORKSPACE MANAGEMENT
# ============================================================================

.PHONY: workspace-list
workspace-list: check-tofu-dir ## List all workspaces
	@echo "Listing workspaces for $(TOFU_DIR)..."
	cd $(TOFU_DIR) && tofu workspace list

.PHONY: workspace-show
workspace-show: check-tofu-dir ## Show current workspace
	@echo "Current workspace for $(TOFU_DIR):"
	cd $(TOFU_DIR) && tofu workspace show

.PHONY: workspace-select
workspace-select: check-tofu-dir ## Select workspace (use WORKSPACE=name or select interactively)
	@if [ "$(origin WORKSPACE)" = "command line" ]; then \
		echo "Selecting workspace '$(WORKSPACE)' for $(TOFU_DIR)..."; \
		cd $(TOFU_DIR) && tofu workspace select $(WORKSPACE); \
	else \
		$(CURDIR)/tofu/scripts/select-workspace.sh $(TOFU_DIR); \
	fi

.PHONY: workspace-new
workspace-new: check-tofu-dir ## Create new workspace (interactive or use WORKSPACE=name)
	@if [ "$(origin WORKSPACE)" = "command line" ]; then \
		if [ "$(WORKSPACE)" = "default" ]; then \
			echo "Error: 'default' is a reserved workspace name."; \
			echo "Please choose a different name."; \
			exit 1; \
		fi; \
		echo "Creating new workspace '$(WORKSPACE)' for $(TOFU_DIR)..."; \
		cd $(TOFU_DIR) && tofu workspace new $(WORKSPACE) || tofu workspace select $(WORKSPACE); \
	else \
		$(CURDIR)/tofu/scripts/new-workspace.sh $(TOFU_DIR); \
	fi

.PHONY: workspace-delete
workspace-delete: check-tofu-dir ## Delete workspace (interactive or use WORKSPACE=name)
	@if [ "$(origin WORKSPACE)" = "command line" ]; then \
		if [ "$(WORKSPACE)" = "default" ]; then \
			echo "Error: Cannot delete 'default' workspace."; \
			exit 1; \
		fi; \
		echo "Deleting workspace '$(WORKSPACE)' for $(TOFU_DIR)..."; \
		cd $(TOFU_DIR) && tofu workspace delete $(WORKSPACE); \
	else \
		$(CURDIR)/tofu/scripts/delete-workspace.sh $(TOFU_DIR); \
	fi

.PHONY: workspace-inspect
workspace-inspect: check-tofu-dir ## Show detailed info about current workspace
	@echo "Workspace Details for $(TOFU_DIR):"
	@echo ""
	@cd $(TOFU_DIR) && echo "  Current Workspace: $$(tofu workspace show)"
	@cd $(TOFU_DIR) && echo "  Module: $(TOFU_DIR)" | sed 's|tofu/||'
	@cd $(TOFU_DIR) && echo "  Resources: $$(tofu state list 2>/dev/null | wc -l)"
	@echo ""
	@echo "  Resources in workspace:"
	@cd $(TOFU_DIR) && tofu state list 2>/dev/null | head -20 | sed 's/^/    /' || echo "    (empty or error)"
	@echo ""

# ============================================================================
# INFRASTRUCTURE (TOFU)
# ============================================================================

.PHONY: check-state-env
check-state-env: check-tofu-dir ## Abort if current state looks like a different ENV (wrong ENV, or shared state key + same workspace)
	@cd $(TOFU_DIR) && \
	if [ "$(WORKSPACE)" != "default" ]; then \
		if ! tofu workspace select "$(WORKSPACE)" >/dev/null 2>&1; then \
			echo "NOTE: could not select workspace '$(WORKSPACE)' (it may not exist or the backend is not initialized); skipping ENV state check."; \
			exit 0; \
		fi; \
	fi; \
	state_modules=$$(tofu state list 2>/dev/null | grep -oE '^module\.[a-z_0-9]+' | sed 's/^module\.//' | sort -u); \
	if [ -n "$$state_modules" ] && [ "$(IGNORE_ENV_MISMATCH)" != "yes" ]; then \
		config_modules=$$(grep -hoE 'module "[a-z_0-9]+"' *.tf 2>/dev/null | sed 's/module "\(.*\)"/\1/' | sort -u); \
		overlap=$$(comm -12 <(printf '%s\n' "$$state_modules") <(printf '%s\n' "$$config_modules")); \
		if [ -z "$$overlap" ]; then \
			echo ""; \
			echo "ERROR: state / ENV mismatch - the current state looks like a DIFFERENT environment than ENV=$(ENV)."; \
			echo "  State has module(s), NONE of which are defined in $(TOFU_DIR):"; \
			echo "$$state_modules" | sed 's/^/    module./'; \
			echo "  Usually this means the wrong ENV, or a shared state key used with the same workspace."; \
			echo "  List candidates with 'make infra-ls', then re-run with the correct ENV, e.g.:"; \
			echo "    make $(MAKECMDGOALS) ENV=airgap   (or ENV=default / ENV=proxy)"; \
			echo "  Override when you are certain: make $(MAKECMDGOALS) IGNORE_ENV_MISMATCH=yes"; \
			exit 1; \
		fi; \
	fi

.PHONY: infra-init
infra-init: check-prereqs check-tofu-dir ## Initialize Tofu
	@echo "Initializing Tofu for $(PROVIDER)/$(ENV)/$(WORKSPACE)..."
	cd $(TOFU_DIR) && tofu init
	@if [ "$(WORKSPACE)" != "default" ]; then \
		echo "Selecting workspace '$(WORKSPACE)'..."; \
		cd $(TOFU_DIR) && tofu workspace select $(WORKSPACE) || (echo "Workspace '$(WORKSPACE)' not found. Create it with: make workspace-new WORKSPACE=$(WORKSPACE)" && exit 1); \
	fi

.PHONY: infra-plan
infra-plan: infra-init check-state-env ## Plan infrastructure changes
	@echo "Planning infrastructure for workspace '$(WORKSPACE)'..."
	cd $(TOFU_DIR) && tofu plan -var-file=terraform.tfvars

.PHONY: infra-up
infra-up: infra-init check-state-env ## Create infrastructure (generates Ansible inventory automatically)
	@echo "Creating $(PROVIDER) infrastructure for $(ENV)/$(WORKSPACE)..."
	cd $(TOFU_DIR) && tofu apply -var-file=terraform.tfvars -auto-approve
	@echo "Generating Ansible inventory..."
	@if cd $(CURDIR)/$(TOFU_DIR) && tofu output -raw airgap_inventory_json > /tmp/tofu-nodes-airgap-$(DISTRO)-$(ENV).json 2>/dev/null && [ -s /tmp/tofu-nodes-airgap-$(DISTRO)-$(ENV).json ]; then \
		cp /tmp/tofu-nodes-airgap-$(DISTRO)-$(ENV).json /tmp/tofu-nodes-$(DISTRO)-$(ENV).json; \
		echo "Using airgap inventory output"; \
	elif cd $(CURDIR)/$(TOFU_DIR) && tofu output -raw cluster_nodes_json > /tmp/tofu-nodes-cluster-$(DISTRO)-$(ENV).json 2>/dev/null && [ -s /tmp/tofu-nodes-cluster-$(DISTRO)-$(ENV).json ]; then \
		cp /tmp/tofu-nodes-cluster-$(DISTRO)-$(ENV).json /tmp/tofu-nodes-$(DISTRO)-$(ENV).json; \
		echo "Using cluster_nodes inventory output"; \
	else \
		echo "Error: No inventory JSON output found in Tofu module $(TOFU_DIR). Has 'make infra-up' been run?"; \
		exit 1; \
	fi
	@$(GENERATE_INVENTORY)

.PHONY: infra-down
infra-down: check-tofu-dir check-state-env ## Destroy infrastructure
	@echo "═══════════════════════════════════════════════════════════════"
	@echo "  Infrastructure Destroy - $(PROVIDER)/$(ENV)/$(WORKSPACE)"
	@echo "═══════════════════════════════════════════════════════════════"
	@echo ""
	@if [ "$(WORKSPACE)" != "default" ]; then \
		echo "Selecting workspace '$(WORKSPACE)'..."; \
		cd $(TOFU_DIR) && tofu workspace select $(WORKSPACE); \
	fi
	@echo "Target Configuration:"
	@echo "  Provider:  $(PROVIDER)"
	@echo "  ENV:      $(ENV)"
	@echo "  Module:   $(TOFU_DIR)"
	@echo "  Workspace: $(WORKSPACE)"
	@echo ""
	@echo "Resources to be destroyed:"
	@(cd $(TOFU_DIR); \
	resources=$$(tofu state list 2>/dev/null | wc -l); \
	if [ "$$resources" -eq 0 ]; then \
		echo "  No resources found (workspace is empty)"; \
		echo ""; \
		echo "Current workspace: $$(tofu workspace show)"; \
		echo ""; \
		if [ "$(AUTO_APPROVE)" = "yes" ]; then confirm="y"; \
		elif [ ! -t 0 ]; then echo "  ERROR: stdin is not a TTY and AUTO_APPROVE is not 'yes'"; echo "  Re-run with: make infra-down AUTO_APPROVE=yes"; exit 1; \
		else read -p "Continue anyway? [y/N] " confirm; fi; \
		[ "$$confirm" = "y" ] || exit 1; \
	else \
		tofu state list 2>/dev/null | head -10 | sed 's/^/  /'; \
		if [ $$resources -gt 10 ]; then \
			echo "  ... and $$((resources - 10)) more"; \
		fi; \
		echo ""; \
		echo "Total: $$resources resource(s)"; \
		echo ""; \
		if [ "$(AUTO_APPROVE)" = "yes" ]; then confirm="y"; \
		elif [ ! -t 0 ]; then echo "  ERROR: stdin is not a TTY and AUTO_APPROVE is not 'yes'"; echo "  Re-run with: make infra-down AUTO_APPROVE=yes"; exit 1; \
		else read -p "Destroy all $(PROVIDER)/$(ENV)/$(WORKSPACE) infrastructure? [y/N] " confirm; fi; \
		[ "$$confirm" = "y" ] || exit 1; \
	fi)
	@echo ""
	@echo "Destroying..."
	@if [ "$(PROVIDER)" = "aws" ]; then \
		cd $(TOFU_DIR) && \
		creds_ok=0; \
		[ -n "$$TF_VAR_aws_access_key" ] && creds_ok=1; \
		[ -n "$$AWS_ACCESS_KEY_ID" ] && creds_ok=1; \
		[ -n "$$AWS_PROFILE" ] && creds_ok=1; \
		grep -qE '^[[:space:]]*aws_access_key[[:space:]]*=' terraform.tfvars 2>/dev/null && creds_ok=1; \
		[ -f "$${AWS_SHARED_CREDENTIALS_FILE:-$$HOME/.aws/credentials}" ] && creds_ok=1; \
		if [ "$$creds_ok" != "1" ]; then \
			echo "WARNING: no AWS credentials detected via env vars, AWS_PROFILE, or shared credentials file."; \
			echo "  The AWS provider may still authenticate via IMDS (instance profile) or web identity, so proceeding."; \
			echo "  If the destroy fails, set one of: TF_VAR_aws_access_key, AWS_ACCESS_KEY_ID, AWS_PROFILE,"; \
			echo "  ~/.aws/credentials, or aws_access_key in $(CURDIR)/$(TOFU_DIR)/terraform.tfvars."; \
		fi; \
	fi
	cd $(TOFU_DIR) && tofu destroy -var-file=terraform.tfvars -auto-approve
	@echo ""
	@echo "✓ Destroy complete"

.PHONY: infra-output
infra-output: ## Show Tofu outputs
	@if [ "$(WORKSPACE)" != "default" ]; then \
		cd $(TOFU_DIR) && tofu workspace select $(WORKSPACE); \
	fi
	cd $(TOFU_DIR) && tofu output

.PHONY: infra-ls
infra-ls: ## List all modules with active Tofu state across all providers/envs/distros
	@echo "Scanning for active infrastructure..."
	@echo ""
	@found=0; \
	while IFS= read -r state_file; do \
		resources=$$(python3 -c "import json; \
			d=json.load(open('$$state_file')); \
			print(len([r for r in d.get('resources',[]) if r.get('mode')=='managed']))" 2>/dev/null || echo 0); \
		if [ "$$resources" -gt 0 ]; then \
			if echo "$$state_file" | grep -q 'terraform.tfstate.d'; then \
				ws=$$(echo "$$state_file" | sed 's|.*/terraform.tfstate.d/\([^/]*\)/.*|\1|'); \
				module=$$(echo "$$state_file" | sed 's|/terraform.tfstate.d/.*||'); \
			else \
				ws="default"; \
				module=$$(dirname "$$state_file"); \
			fi; \
			printf "  ACTIVE  %-50s  [%s]  (%s resources)\n" "$$module" "$$ws" "$$resources"; \
			found=1; \
		fi; \
	done < <(find tofu -name "terraform.tfstate" 2>/dev/null | sort); \
	echo ""; \
	if [ "$$found" -eq 0 ]; then \
		echo "  No active infrastructure found."; \
	else \
		echo "Run 'make infra-scan' for detailed view, 'make infra-nuke' to destroy all."; \
	fi

.PHONY: infra-scan
infra-scan: ## Detailed scan of all infrastructure across modules/workspaces
	@echo "╔════════════════════════════════════════════════════════════════╗"
	@echo "║  Infrastructure Scanner - All Modules & Workspaces             ║"
	@echo "╚════════════════════════════════════════════════════════════════╝"
	@echo ""
	@found=0; \
	while IFS= read -r state_file; do \
		resources=$$(python3 -c "import json; \
			d=json.load(open('$$state_file')); \
			print(len([r for r in d.get('resources',[]) if r.get('mode')=='managed']))" 2>/dev/null || echo 0); \
		if [ "$$resources" -gt 0 ]; then \
			if echo "$$state_file" | grep -q 'terraform.tfstate.d'; then \
				ws=$$(echo "$$state_file" | sed 's|.*/terraform.tfstate.d/\([^/]*\)/.*|\1|'); \
				module=$$(echo "$$state_file" | sed 's|/terraform.tfstate.d/.*||'); \
			else \
				ws="default"; \
				module=$$(dirname "$$state_file"); \
			fi; \
			module_display=$$(echo "$$module" | sed 's|^tofu/||'); \
			printf "📍 %s [%s]\n" "$$module_display" "$$ws"; \
			printf "   Resources: %s\n" "$$resources"; \
			printf "   State: %s\n" "$$state_file"; \
			(cd "$$module" && tofu workspace select "$$ws" >/dev/null 2>&1 && \
				tofu state list 2>/dev/null | head -5 | sed 's/^/     /'); \
			echo ""; \
			found=1; \
		fi; \
	done < <(find tofu -name "terraform.tfstate" 2>/dev/null | sort); \
	if [ "$$found" -eq 0 ]; then \
		echo "  No active infrastructure found."; \
	fi

.PHONY: infra-nuke
infra-nuke: ## Destroy ALL active infrastructure across all modules (end-of-day cleanup)
	@echo "WARNING: This will destroy ALL active Tofu-managed infrastructure."
	@echo ""
	@$(MAKE) --no-print-directory infra-ls
	@echo ""
	@if [ "$(AUTO_APPROVE)" = "yes" ]; then confirm="y"; else read -p "Destroy all listed infrastructure? [y/N] " confirm; fi; \
	[ "$$confirm" = "y" ] || { echo "Aborted."; exit 1; }
	@echo ""
	@errors=0; \
	while IFS= read -r state_file; do \
		resources=$$(python3 -c "import json; \
			d=json.load(open('$$state_file')); \
			print(len([r for r in d.get('resources',[]) if r.get('mode')=='managed']))" 2>/dev/null || echo 0); \
		if [ "$$resources" -gt 0 ]; then \
			if echo "$$state_file" | grep -q 'terraform.tfstate.d'; then \
				ws=$$(echo "$$state_file" | sed 's|.*/terraform.tfstate.d/\([^/]*\)/.*|\1|'); \
				module=$$(echo "$$state_file" | sed 's|/terraform.tfstate.d/.*||'); \
			else \
				ws="default"; \
				module=$$(dirname "$$state_file"); \
			fi; \
			if [ ! -f "$$module/terraform.tfvars" ]; then \
				echo "  SKIP  $$module [$$ws] — terraform.tfvars not found, destroy manually"; \
				continue; \
			fi; \
			echo "Destroying $$module [$$ws]..."; \
			if [ "$$ws" = "default" ]; then \
				(cd "$$module" && tofu destroy -var-file=terraform.tfvars -auto-approve) || errors=$$((errors+1)); \
			else \
				(cd "$$module" && tofu workspace select "$$ws" 2>/dev/null && tofu destroy -var-file=terraform.tfvars -auto-approve) || errors=$$((errors+1)); \
			fi; \
		fi; \
	done < <(find tofu -name "terraform.tfstate" 2>/dev/null | sort); \
	echo ""; \
	if [ "$$errors" -gt 0 ]; then \
		echo "WARNING: $$errors module(s) failed to destroy. Check output above."; \
		exit 1; \
	else \
		echo "All infrastructure destroyed."; \
	fi

.PHONY: infra-ls-remote
infra-ls-remote: ## List remote (S3-backed) workspaces with resources for the current module
	@$(CURDIR)/tofu/scripts/remote-state.sh list \
		--module "$(TOFU_DIR)" \
		$(if $(BUCKET),--bucket "$(BUCKET)") \
		$(if $(KEY),--key "$(KEY)") \
		$(if $(REGION),--region "$(REGION)") \
		$(if $(NUKE_FILTER),--filter "$(NUKE_FILTER)")

# NOTE on why infra-nuke is not enough: it scans ONLY local state files
#   (`find tofu -name "terraform.tfstate"`). With an S3 backend there are no
#   local state files, so infra-nuke finds nothing. infra-nuke-remote reads
#   state directly from the S3 backend and destroys per-workspace.
#
# Override the module/backend with BUCKET= KEY= REGION=, scope with NUKE_FILTER
# (regex on workspace name, e.g. NUKE_FILTER='jenkins_e2e_.*'). To clean up
# leftover empty workspace folders afterwards, use 'make infra-empty-folders'.
.PHONY: infra-nuke-remote
infra-nuke-remote: ## Destroy all remote (S3-backed) workspaces for the current module
	@$(CURDIR)/tofu/scripts/remote-state.sh destroy \
		--module "$(TOFU_DIR)" \
		$(if $(BUCKET),--bucket "$(BUCKET)") \
		$(if $(KEY),--key "$(KEY)") \
		$(if $(REGION),--region "$(REGION)") \
		$(if $(VAR_FILE),--var-file "$(VAR_FILE)") \
		$(if $(NUKE_FILTER),--filter "$(NUKE_FILTER)") \
		$(if $(filter yes,$(DRY_RUN)),--dry-run) \
		$(if $(filter yes,$(AUTO_APPROVE)),--auto-approve)

.PHONY: infra-empty-folders
infra-empty-folders: ## Remove empty workspace folders (0-resource states) from the current module's bucket
	@$(CURDIR)/tofu/scripts/remote-state.sh empty-folders \
		--module "$(TOFU_DIR)" \
		$(if $(BUCKET),--bucket "$(BUCKET)") \
		$(if $(KEY),--key "$(KEY)") \
		$(if $(REGION),--region "$(REGION)") \
		$(if $(NUKE_FILTER),--filter "$(NUKE_FILTER)") \
		$(if $(filter yes,$(PURGE)),--purge) \
		$(if $(filter yes,$(DELETE)),--delete) \
		$(if $(filter yes,$(AUTO_APPROVE)),--auto-approve)

.PHONY: infra-stale-folders
infra-stale-folders: ## Remove STALE workspace folders (state lists resources that are gone in AWS) — verified
	@$(CURDIR)/tofu/scripts/remote-state.sh stale-folders \
		--module "$(TOFU_DIR)" \
		$(if $(BUCKET),--bucket "$(BUCKET)") \
		$(if $(KEY),--key "$(KEY)") \
		$(if $(REGION),--region "$(REGION)") \
		$(if $(NUKE_FILTER),--filter "$(NUKE_FILTER)") \
		$(if $(filter yes,$(PURGE)),--purge) \
		$(if $(filter yes,$(DELETE)),--delete) \
		$(if $(filter yes,$(AUTO_APPROVE)),--auto-approve)

# NOTE: the targets above prune state OBJECTS inside the module's backend
#   bucket — none of them delete BUCKETS. Leftover 0-object state buckets
#   accumulate in the account (one per abandoned test setup); this target
#   finds every verifiably-empty bucket and removes it. The module's own
#   backend bucket and any 'do-not-delete-*' bucket are always protected.
.PHONY: infra-empty-buckets
infra-empty-buckets: ## Remove EMPTY S3 buckets (0 objects) account-wide; scope with NUKE_FILTER='...'
	@$(CURDIR)/tofu/scripts/remote-state.sh empty-buckets \
		--module "$(TOFU_DIR)" \
		$(if $(NUKE_FILTER),--filter "$(NUKE_FILTER)") \
		$(if $(filter yes,$(DELETE)),--delete) \
		$(if $(filter yes,$(AUTO_APPROVE)),--auto-approve)

# ============================================================================
# CLUSTER DEPLOYMENT (ANSIBLE)
# ============================================================================

.PHONY: bootstrap-python
bootstrap-python: check-inventory ## Bootstrap Python 3.9+ on target nodes
	@# Windows nodes are excluded: Ansible uses ansible.windows modules over PowerShell, no Python needed.
	@echo "Bootstrapping Python on target nodes..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) --limit 'all:!windows_workers' ansible/$(DISTRO)/shared/bootstrap-python.yml -v $(ANSIBLE_EXTRA_VARS)

.PHONY: cluster
cluster: check-inventory bootstrap-python ## Install Kubernetes cluster (use TARGET_GROUP=downstream for airgap multi-cluster)
	@echo "Installing $(DISTRO) cluster ($(ENV) environment$(if $(TARGET_GROUP), on '$(TARGET_GROUP)' group,))..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) $(CLUSTER_PLAYBOOK) -v $(ANSIBLE_EXTRA_VARS) $(TARGET_EXTRA_VARS)

.PHONY: agents
agents: check-inventory ## Setup additional agent nodes
	@echo "Setting up agent nodes..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) ansible/$(DISTRO)/shared/playbooks/setup/setup-agent-nodes.yml -v $(ANSIBLE_EXTRA_VARS)

.PHONY: windows-agents
windows-agents: check-inventory ## Join Windows agents (windows_workers group) to an existing RKE2 cluster
	@if [ "$(DISTRO)" != "rke2" ]; then \
		echo "ERROR: Windows agents are only supported on DISTRO=rke2"; exit 1; \
	fi
	@if [ "$(ENV)" != "default" ]; then \
		echo "ERROR: Windows agents are not supported with ENV=$(ENV) (air-gap has no Windows installer)"; exit 1; \
	fi
	@echo "Joining Windows agents to the cluster..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) ansible/$(DISTRO)/shared/playbooks/setup/setup-windows-agent-nodes.yml -v \
		--extra-vars "@$(ANSIBLE_DIR)/vars.yaml" $(ANSIBLE_EXTRA_VARS)

.PHONY: rancher
rancher: check-inventory ## Deploy Rancher to cluster
	@if [ -z "$(RANCHER_PLAYBOOK)" ]; then \
		echo "ERROR: 'rancher' is not supported for ENV=$(ENV) (no Rancher playbook)."; exit 1; \
	fi
	@echo "Deploying Rancher..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg KUBECONFIG_FILE=$(KUBECONFIG_FILE); \
	ansible-playbook -i $(INVENTORY) $(RANCHER_PLAYBOOK) -v $(ANSIBLE_EXTRA_VARS)

.PHONY: registry
registry: check-inventory ## Configure private registry on cluster nodes
	@echo "Configuring private registry..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) $(ANSIBLE_DIR)/playbooks/deploy/rke2-registry-config-playbook.yml -v $(ANSIBLE_EXTRA_VARS)

.PHONY: upgrade-cluster
upgrade: check-inventory ## Upgrade Kubernetes cluster
	@echo "Upgrading $(DISTRO) cluster..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) $(ANSIBLE_DIR)/playbooks/deploy/$(DISTRO)-upgrade-playbook.yml -v $(ANSIBLE_EXTRA_VARS)

.PHONY: kubectl-setup
kubectl-setup: check-inventory ## Setup kubectl access on bastion
	@echo "Setting up kubectl access..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) ansible/$(DISTRO)/shared/playbooks/setup/setup-kubectl-access.yml -v $(ANSIBLE_EXTRA_VARS)

.PHONY: ui-plugin-mirror
ui-plugin-mirror: check-inventory ## Mirror ui-plugin-charts on the bastion for airgap UI extension installs (ENV=airgap)
	@echo "Mirroring ui-plugin-charts on the bastion..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) $(ANSIBLE_DIR)/playbooks/setup/ui-plugin-mirror-playbook.yml -v $(ANSIBLE_EXTRA_VARS)

.PHONY: charts-mirror
charts-mirror: check-inventory ## Mirror rancher-charts on the bastion for airgap catalog installs (ENV=airgap)
	@echo "Mirroring rancher-charts on the bastion..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) $(ANSIBLE_DIR)/playbooks/setup/charts-mirror-playbook.yml -v $(ANSIBLE_EXTRA_VARS)


.PHONY: downstream
downstream: check-inventory ## Register an existing airgap cluster into Rancher as a downstream (requires ENV=airgap and TARGET_GROUP, e.g. TARGET_GROUP=downstream)
	@if [ "$(ENV)" != "airgap" ]; then \
		echo "ERROR: 'downstream' target only applies to ENV=airgap"; exit 1; \
	fi
	@if [ -z "$(TARGET_GROUP)" ]; then \
		echo "ERROR: 'downstream' requires TARGET_GROUP (the inventory group of the cluster to register into Rancher)."; \
		echo "       Example: make downstream ENV=airgap TARGET_GROUP=downstream"; \
		exit 1; \
	fi
	@if [ -z "$(DOWNSTREAM_PLAYBOOK)" ] || [ ! -f "$(DOWNSTREAM_PLAYBOOK)" ]; then \
		echo "ERROR: downstream playbook not found: $(DOWNSTREAM_PLAYBOOK)"; exit 1; \
	fi
	@echo "Registering '$(TARGET_GROUP)' cluster into Rancher as downstream..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) $(DOWNSTREAM_PLAYBOOK) -v $(ANSIBLE_EXTRA_VARS) $(TARGET_EXTRA_VARS)

# ============================================================================
# RANCHER DOWNSTREAM CLUSTER (TOFU)
# ============================================================================
# Creates a Rancher-managed downstream cluster by calling the Rancher API via
# the tofu/rancher/cluster module. This is distinct from the infra modules
# (TOFU_DIR), which only provision raw VMs. Required inputs:
#   * DOWNSTREAM_TFVARS - your cluster vars (kubernetes_version, machine_pools,
#                         cloud_provider, node_config, ...). Defaults to the
#                         in-repo sample tofu/rancher/cluster/vars.tfvars;
#                         override with DOWNSTREAM_TFVARS=<path>.
#   * RANCHER_TFVARS    - fqdn + api_key written by the Rancher install
#                         (ansible/rancher/default-ha/generated.tfvars).
# Override WORKSPACE to manage multiple downstream clusters independently,
# and AUTO_APPROVE=yes to skip prompts (CI).

# Paths are made absolute because the tofu targets cd into DOWNSTREAM_TOFU_DIR before running.
DOWNSTREAM_VAR_FILES := -var-file=$(abspath $(DOWNSTREAM_TFVARS)) -var-file=$(abspath $(RANCHER_TFVARS))

.PHONY: check-downstream-tofu
check-downstream-tofu: check-prereqs ## Validate downstream tofu inputs (DOWNSTREAM_TFVARS + RANCHER_TFVARS)
	@if [ ! -d "$(DOWNSTREAM_TOFU_DIR)" ]; then \
		echo "Error: downstream tofu module not found: $(DOWNSTREAM_TOFU_DIR)"; exit 1; \
	fi
	@if [ -z "$(DOWNSTREAM_TFVARS)" ]; then \
		echo "Error: DOWNSTREAM_TFVARS is empty (cleared explicitly?)."; \
		echo "       Pass your cluster vars: make downstream-tofu DOWNSTREAM_TFVARS=<path-to-tfvars>"; \
		exit 1; \
	fi
	@if [ ! -f "$(DOWNSTREAM_TFVARS)" ]; then \
		echo "Error: DOWNSTREAM_TFVARS not found: $(DOWNSTREAM_TFVARS)"; exit 1; \
	fi
	@if [ ! -f "$(RANCHER_TFVARS)" ]; then \
		echo "Error: Rancher generated.tfvars not found at $(RANCHER_TFVARS)."; \
		echo "       Install/refresh Rancher first (e.g. 'make rancher') or override: RANCHER_TFVARS=<path>"; \
		exit 1; \
	fi

.PHONY: downstream-tofu-init
downstream-tofu-init: check-downstream-tofu ## Initialize Tofu for the downstream cluster module (selects/creates WORKSPACE)
	@echo "Initializing Tofu for $(DOWNSTREAM_TOFU_DIR) (workspace '$(WORKSPACE)')..."
	@cd $(DOWNSTREAM_TOFU_DIR) && tofu init
	@if [ "$(WORKSPACE)" != "default" ]; then \
		echo "Selecting/creating workspace '$(WORKSPACE)'..."; \
		cd $(DOWNSTREAM_TOFU_DIR) && { tofu workspace select $(WORKSPACE) || tofu workspace new $(WORKSPACE); }; \
	fi

.PHONY: downstream-tofu-plan
downstream-tofu-plan: downstream-tofu-init ## Plan downstream cluster changes
	@echo "Planning downstream cluster for workspace '$(WORKSPACE)'..."
	cd $(DOWNSTREAM_TOFU_DIR) && tofu plan $(DOWNSTREAM_VAR_FILES)

.PHONY: downstream-tofu
downstream-tofu: downstream-tofu-init ## Create/apply the Rancher-managed downstream cluster (DOWNSTREAM_TFVARS=... optional, defaults to tofu/rancher/cluster/vars.tfvars)
	@echo "Applying downstream cluster for workspace '$(WORKSPACE)'..."
	cd $(DOWNSTREAM_TOFU_DIR) && tofu apply $(DOWNSTREAM_VAR_FILES) $(if $(filter yes,$(AUTO_APPROVE)),-auto-approve)

.PHONY: downstream-tofu-destroy
downstream-tofu-destroy: downstream-tofu-init ## Destroy the downstream cluster (AUTO_APPROVE=yes to skip prompt)
	@echo "═══════════════════════════════════════════════════════════════"
	@echo "  Downstream Cluster Destroy - workspace '$(WORKSPACE)'"
	@echo "═══════════════════════════════════════════════════════════════"
	@cd $(DOWNSTREAM_TOFU_DIR) && \
		resources=$$(tofu state list 2>/dev/null | wc -l); \
		echo "Resources in state: $$resources"; \
		if [ "$(AUTO_APPROVE)" = "yes" ]; then confirm="y"; \
		elif [ ! -t 0 ]; then echo "  ERROR: stdin is not a TTY and AUTO_APPROVE is not 'yes'"; echo "  Re-run with: make downstream-tofu-destroy AUTO_APPROVE=yes"; exit 1; \
		else read -p "Destroy downstream cluster in workspace '$(WORKSPACE)'? [y/N] " confirm; fi; \
		[ "$$confirm" = "y" ] || { echo "Aborted."; exit 1; }
	cd $(DOWNSTREAM_TOFU_DIR) && tofu destroy $(DOWNSTREAM_VAR_FILES) -auto-approve
	@echo ""
	@echo "✓ Downstream cluster destroyed"

.PHONY: downstream-tofu-output
downstream-tofu-output: downstream-tofu-init ## Show downstream cluster tofu outputs
	cd $(DOWNSTREAM_TOFU_DIR) && tofu output

# ============================================================================
# UTILITIES
# ============================================================================

.PHONY: test-ssh
test-ssh: check-inventory ## Test SSH connectivity to all nodes
	@echo "Testing SSH connectivity..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-playbook -i $(INVENTORY) $(ANSIBLE_DIR)/playbooks/debug/test-ssh-connectivity.yml -v

.PHONY: status
status: check-inventory ## Show cluster status
	@echo "Cluster Status ($(DISTRO)/$(ENV)):"
	@echo ""
	@if [ "$(ENV)" = "airgap" ]; then \
		echo "=== Nodes ==="; \
		export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
		ansible -i $(INVENTORY) bastion -m shell -a "kubectl get nodes -o wide" 2>/dev/null || echo "Could not get cluster status"; \
		echo ""; \
		echo "=== Rancher Pods ==="; \
		ansible -i $(INVENTORY) bastion -m shell -a "kubectl get pods -n cattle-system 2>/dev/null || echo 'Rancher not deployed'" 2>/dev/null || true; \
	elif [ -f "$(KUBECONFIG_FILE)" ]; then \
		echo "=== Nodes ==="; \
		kubectl --kubeconfig $(KUBECONFIG_FILE) get nodes -o wide || echo "Could not get cluster status"; \
		echo "=== kube-system Pods ==="; \
		kubectl --kubeconfig $(KUBECONFIG_FILE) get pods -n kube-system -o wide || echo "Could not get cluster status"; \
		echo ""; \
		echo "=== Rancher Pods ==="; \
		kubectl --kubeconfig $(KUBECONFIG_FILE) get pods -n cattle-system 2>/dev/null || echo "Rancher not deployed"; \
	else \
		echo "No kubeconfig found at $(KUBECONFIG_FILE)"; \
		echo "Run 'make cluster' first to deploy the cluster."; \
	fi

.PHONY: images
images: check-inventory ## List all container images and tags running in the cluster
	@echo "Container Images ($(DISTRO)/$(ENV)):"
	@echo ""
	@set -o pipefail; if [ "$(ENV)" = "airgap" ]; then \
		echo "(airgap: reporting the cluster configured on the bastion — see 'make kubectl-setup')"; \
		export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
		ansible -i $(INVENTORY) bastion -m shell -a "command -v kubectl >/dev/null 2>&1 && kubectl get pods -A -o jsonpath='{..image}' | tr -s '[[:space:]]' '\n' | sort -u" || echo "Could not list images — is kubectl set up on the bastion? Run 'make kubectl-setup' first."; \
	elif [ -f "$(KUBECONFIG_FILE)" ]; then \
		kubectl --kubeconfig $(KUBECONFIG_FILE) get pods -A -o jsonpath='{..image}' | tr -s '[[:space:]]' '\n' | sort -u || echo "Could not list images"; \
	else \
		echo "No kubeconfig found at $(KUBECONFIG_FILE)"; \
		echo "Run 'make cluster' first to deploy the cluster."; \
		exit 1; \
	fi

.PHONY: images-digests
images-digests: check-inventory ## List pulled image digests (true versions behind mutable tags)
	@echo "Container Image Digests ($(DISTRO)/$(ENV)):"
	@echo ""
	@set -o pipefail; if [ "$(ENV)" = "airgap" ]; then \
		echo "(airgap: reporting the cluster configured on the bastion — see 'make kubectl-setup')"; \
		export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
		ansible -i $(INVENTORY) bastion -m shell -a "command -v kubectl >/dev/null 2>&1 && kubectl get pods -A -o jsonpath='{..imageID}' | tr -s '[[:space:]]' '\n' | sort -u | grep -v '^$$'" || echo "Could not list images — is kubectl set up on the bastion? Run 'make kubectl-setup' first."; \
	elif [ -f "$(KUBECONFIG_FILE)" ]; then \
		kubectl --kubeconfig $(KUBECONFIG_FILE) get pods -A -o jsonpath='{..imageID}' | tr -s '[[:space:]]' '\n' | sort -u | grep -v '^$$' || echo "Could not list images"; \
	else \
		echo "No kubeconfig found at $(KUBECONFIG_FILE)"; \
		echo "Run 'make cluster' first to deploy the cluster."; \
		exit 1; \
	fi

.PHONY: rancher-info
rancher-info: ## Display Rancher login information (URL, admin password, API token)
	@python3 scripts/show_rancher_info.py --env $(ENV) --distro $(DISTRO) --root $(CURDIR)

.PHONY: ssh-bastion
ssh-bastion: check-inventory ## SSH to bastion host
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	BASTION=$$(ansible-inventory -i $(INVENTORY) --host bastion-node 2>/dev/null | grep '"bastion_host"' | cut -d'"' -f4); \
	KEY=$$(ansible-inventory -i $(INVENTORY) --host bastion-node 2>/dev/null | grep '"ssh_private_key_file"' | cut -d'"' -f4); \
	USER=$$(ansible-inventory -i $(INVENTORY) --host bastion-node 2>/dev/null | grep '"bastion_user"' | cut -d'"' -f4); \
	KEY=$$(eval echo $$KEY); \
	echo "Connecting to bastion: $$USER@$$BASTION"; \
	ssh -i $$KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ProxyCommand=none $$USER@$$BASTION

.PHONY: ping
ping: check-inventory ## Ping all hosts
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible -i $(INVENTORY) all -m ping

.PHONY: inventory-graph
inventory-graph: check-inventory ## Show inventory structure
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
	ansible-inventory -i $(INVENTORY) --graph

.PHONY: clean
clean: ## Clean local temporary files
	@echo "Cleaning local temporary files..."
	rm -f /tmp/ansible-rke2-bundle.tar.gz
	rm -f /tmp/ansible-k3s-bundle.tar.gz
	rm -f /tmp/rke2-*.yaml
	rm -f /tmp/k3s-*.yaml
	rm -f *-upgrade-readiness-*.txt
	@echo "Local cleanup complete"

# ============================================================================
# COMBINED WORKFLOWS
# ============================================================================

.PHONY: all
all: infra-up cluster $(REGISTRY_TARGET) $(UI_PLUGIN_MIRROR_TARGET) $(CHARTS_MIRROR_TARGET) $(if $(strip $(RANCHER_PLAYBOOK)),rancher) ## Full setup: infrastructure + cluster + Rancher when configured
	@echo ""
	@echo "Full $(DISTRO) $(ENV) environment setup complete!"
	@if [ -z "$(strip $(RANCHER_PLAYBOOK))" ]; then \
		echo "NOTE: ENV=$(ENV) has no Rancher deploy step; skipped 'rancher'."; \
	fi
	@echo ""
	@$(MAKE) status DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER)

.PHONY: setup-from-infra
setup-from-infra: check-inventory cluster $(REGISTRY_TARGET) $(UI_PLUGIN_MIRROR_TARGET) $(CHARTS_MIRROR_TARGET) $(if $(strip $(RANCHER_PLAYBOOK)),rancher) ## Setup cluster + Rancher when configured (infra exists)
	@echo ""
	@echo "$(DISTRO) $(ENV) setup complete!"
	@if [ -z "$(strip $(RANCHER_PLAYBOOK))" ]; then \
		echo "NOTE: ENV=$(ENV) has no Rancher deploy step; skipped 'rancher'."; \
	fi
	@echo ""
	@$(MAKE) status DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER)

.PHONY: airgap-downstream
airgap-downstream: check-inventory ## Full airgap multi-cluster: downstream RKE2 + rancher RKE2 + Rancher + register downstream
	@if [ "$(ENV)" != "airgap" ]; then \
		echo "ERROR: 'airgap-downstream' requires ENV=airgap"; exit 1; \
	fi
	@echo ""
	@echo "==> [1/5] Installing $(DISTRO) on downstream group..."
	@$(MAKE) cluster DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER) TARGET_GROUP=downstream
	@echo ""
	@echo "==> [2/5] Configuring private registry on downstream group..."
	@export ANSIBLE_CONFIG=$(ANSIBLE_DIR)/ansible.cfg; \
		ansible-playbook -i $(INVENTORY) $(ANSIBLE_DIR)/playbooks/deploy/$(DISTRO)-registry-config-playbook.yml -e target=downstream -v $(ANSIBLE_EXTRA_VARS)
	@echo ""
	@echo "==> [3/5] Installing $(DISTRO) on rancher group..."
	@$(MAKE) cluster DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER) TARGET_GROUP=rancher

	# Standalone ui-plugin-charts mirror (opt-in, same gate as 'all'/'setup-from-infra').
	# Must run before the Rancher deploy: add-downstream/[4/5] inject the mirror URL
	# into the cattle config only when the bastion mirror fact exists.
	@if [ -n "$(UI_PLUGIN_MIRROR_TARGET)" ]; then \
		echo "==> Standing up ui-plugin-charts mirror on the bastion (ENABLE_UI_PLUGIN_MIRROR=yes)..."; \
		$(MAKE) $(UI_PLUGIN_MIRROR_TARGET) DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER); \
	fi
	# Standalone rancher-charts mirror (opt-in, same gate as 'all'/'setup-from-infra').
	# Must run before the Rancher deploy: the deploy repoints the rancher-charts
	# ClusterRepo at the mirror only when the bastion mirror fact exists.
	@if [ -n "$(CHARTS_MIRROR_TARGET)" ]; then \
		echo "==> Standing up rancher-charts mirror on the bastion (ENABLE_CHARTS_MIRROR=yes)..."; \
		$(MAKE) $(CHARTS_MIRROR_TARGET) DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER); \
	fi
	@echo "==> [4/5] Deploying Rancher on rancher group..."
	# Intentionally clear TARGET_GROUP so the Rancher deploy step never inherits a
	# stray target group from the command line or an earlier step in this flow.
	@$(MAKE) rancher DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER) TARGET_GROUP=
	@echo ""
	@echo "==> [5/5] Registering downstream cluster into Rancher..."
	@$(MAKE) downstream DISTRO=$(DISTRO) ENV=$(ENV) PROVIDER=$(PROVIDER) TARGET_GROUP=downstream
	@echo ""
	@echo "Airgap Rancher + downstream cluster setup complete!"

# ============================================================================
# DEBUG
# ============================================================================

.PHONY: debug-vars
debug-vars: ## Show current variable values
	@echo "Configuration Variables:"
	@echo "  DISTRO      = $(DISTRO)"
	@echo "  ENV         = $(ENV)"
	@echo "  PROVIDER    = $(PROVIDER)"
	@echo ""
	@echo "Derived Paths:"
	@echo "  TOFU_DIR         = $(TOFU_DIR)"
	@echo "  ANSIBLE_DIR      = $(ANSIBLE_DIR)"
	@echo "  INVENTORY        = $(INVENTORY)"
	@echo "  CLUSTER_PLAYBOOK = $(CLUSTER_PLAYBOOK)"
	@echo "  RANCHER_PLAYBOOK = $(RANCHER_PLAYBOOK)"
	@echo "  KUBECONFIG_FILE  = $(KUBECONFIG_FILE)"
	@echo "  GROUP_VARS       = $(GROUP_VARS)"
	@echo ""
	@echo "Directory Status:"
	@echo "  Tofu dir exists:       $$([ -d "$(TOFU_DIR)" ] && echo "yes" || echo "no")"
	@echo "  Ansible dir exists:    $$([ -d "$(ANSIBLE_DIR)" ] && echo "yes" || echo "no")"
	@echo "  Inventory exists:      $$([ -f "$(INVENTORY)" ] && echo "yes" || echo "no")"

# Extra vars support. The mirror gates are prepended so an explicit
# enable_ui_plugin_mirror=.../enable_charts_mirror=... in EXTRA_VARS takes
# precedence (later keys win).
ANSIBLE_EXTRA_VARS_KEYS := $(strip $(UI_PLUGIN_MIRROR_ANSIBLE_VAR) $(CHARTS_MIRROR_ANSIBLE_VAR) $(EXTRA_VARS))
ifneq ($(ANSIBLE_EXTRA_VARS_KEYS),)
ANSIBLE_EXTRA_VARS := --extra-vars "$(ANSIBLE_EXTRA_VARS_KEYS)"
else
ANSIBLE_EXTRA_VARS :=
endif

# ============================================================================
# SUPPLY CHAIN VERIFICATION
# ============================================================================

.PHONY: verify
verify: ## Verify supply chain integrity (checksums, pins, lock files)
	@echo "Verifying supply chain integrity..."
	@echo ""
	@echo "Checking requirements.txt version pins..."
	@grep -q '==' requirements.txt && echo "  OK: requirements.txt has pinned versions" || (echo "  FAIL: requirements.txt missing pinned versions" && exit 1)
	@echo "Checking requirements.yml version pins..."
	@grep -q 'version:' requirements.yml && echo "  OK: requirements.yml has pinned versions" || (echo "  FAIL: requirements.yml missing pinned versions" && exit 1)
	@echo "Checking .terraform.lock.hcl files..."
	@found=0; \
	while IFS= read -r lockfile; do \
		printf "  Found: %s\n" "$$lockfile"; \
		found=1; \
	done < <(find tofu -name '.terraform.lock.hcl' 2>/dev/null | sort); \
	if [ "$$found" -eq 0 ]; then \
		echo "  WARNING: No .terraform.lock.hcl files found. Run 'tofu init' in each module."; \
	fi
	@echo ""
	@echo "Checking download_verify role exists..."
	@test -f ansible/roles/download_verify/tasks/main.yml && echo "  OK: download_verify role present" || (echo "  FAIL: download_verify role missing" && exit 1)
	@echo ""
	@echo "All supply chain checks passed."
