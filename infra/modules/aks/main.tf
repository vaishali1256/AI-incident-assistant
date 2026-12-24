resource "azurerm_user_assigned_identity" "cluster" {
  name                = "id-aks-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

# The nodes use a second identity, so a pod that takes over a node cannot
# change the network.
resource "azurerm_user_assigned_identity" "nodes" {
  name                = "id-nodes-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

# The cluster attaches that identity to each node it creates.
resource "azurerm_role_assignment" "attach_node_identity" {
  scope                = azurerm_user_assigned_identity.nodes.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = azurerm_user_assigned_identity.cluster.principal_id
  principal_type       = "ServicePrincipal"
}

# Lets the nodes pull images without a registry password.
resource "azurerm_role_assignment" "pull_images" {
  scope                = var.registry_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.nodes.principal_id
  principal_type       = "ServicePrincipal"
}

# The cluster manages load balancers and routes in our network, not its own.
resource "azurerm_role_assignment" "network" {
  scope                = var.network_id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.cluster.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_kubernetes_cluster" "main" {
  name                = "aks-aia-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  node_resource_group = "${var.resource_group_name}-nodes"
  dns_prefix          = "aia-${var.name}"
  kubernetes_version  = var.kubernetes_version
  sku_tier            = "Standard"
  tags                = var.tags

  # People sign in with Entra ID, and Azure roles decide what they can do.
  # There is no shared admin password to leak.
  local_account_disabled = true
  azure_active_directory_role_based_access_control {
    azure_rbac_enabled = true
    tenant_id          = var.tenant_id
  }

  # Lets a pod use its own Azure identity, without a stored secret.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  # KEDA scales the workers by the length of the alert queue.
  workload_autoscaler_profile {
    keda_enabled = true
  }

  # Sessions last hours, so nothing should upgrade in the middle of one.
  # A permanent cluster would turn both channels on.
  node_os_upgrade_channel = "None"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.cluster.id]
  }

  kubelet_identity {
    client_id                 = azurerm_user_assigned_identity.nodes.client_id
    object_id                 = azurerm_user_assigned_identity.nodes.principal_id
    user_assigned_identity_id = azurerm_user_assigned_identity.nodes.id
  }

  default_node_pool {
    name                        = "system"
    vm_size                     = var.node_size
    node_count                  = var.node_count
    auto_scaling_enabled        = true
    min_count                   = var.node_count
    max_count                   = var.node_count + 1 # One more, if the pods no longer fit.
    zones                       = ["1", "2", "3"]
    vnet_subnet_id              = var.nodes_subnet_id
    os_disk_size_gb             = 64
    temporary_name_for_rotation = "systemtmp"

    upgrade_settings {
      max_surge = "1"
    }
  }

  node_provisioning_profile {
    mode = "Manual"
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    pod_cidr            = "192.168.0.0/16"
    service_cidr        = "172.16.0.0/16"
    dns_service_ip      = "172.16.0.10"
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
  }

  key_vault_secrets_provider {
    secret_rotation_enabled = true
  }

  oms_agent {
    log_analytics_workspace_id      = var.log_analytics_workspace_id
    msi_auth_for_monitoring_enabled = true
  }

  lifecycle {
    ignore_changes = [default_node_pool[0].node_count] # The autoscaler may have changed it.
  }

  depends_on = [
    azurerm_role_assignment.network,
    azurerm_role_assignment.attach_node_identity,
    azurerm_role_assignment.pull_images,
  ]
}

# Container logs, Kubernetes events and basic performance data.
resource "azurerm_monitor_data_collection_rule" "containers" {
  name                = "dcr-containers-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  destinations {
    log_analytics {
      name                  = "workspace"
      workspace_resource_id = var.log_analytics_workspace_id
    }
  }

  data_flow {
    streams      = local.log_streams
    destinations = ["workspace"]
  }

  data_sources {
    extension {
      name           = "ContainerInsightsExtension"
      extension_name = "ContainerInsights"
      streams        = local.log_streams
      extension_json = jsonencode({
        dataCollectionSettings = {
          interval               = "1m"
          namespaceFilteringMode = "Off"
          enableContainerLogV2   = true
        }
      })
    }
  }
}

locals {
  log_streams = [
    "Microsoft-ContainerLogV2",
    "Microsoft-KubeEvents",
    "Microsoft-KubePodInventory",
    "Microsoft-KubeNodeInventory",
    "Microsoft-Perf",
  ]
}

resource "azurerm_monitor_data_collection_rule_association" "containers" {
  # Azure looks for this exact name.
  name                    = "ContainerInsightsExtension"
  target_resource_id      = azurerm_kubernetes_cluster.main.id
  data_collection_rule_id = azurerm_monitor_data_collection_rule.containers.id
}

# Who signed in to the cluster and what they changed.
resource "azurerm_monitor_diagnostic_setting" "cluster" {
  name                           = "audit"
  target_resource_id             = azurerm_kubernetes_cluster.main.id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "kube-audit-admin"
  }

  enabled_log {
    category = "guard"
  }
}

# Flux runs in the cluster and installs what the repository describes. The
# pipeline therefore never needs access to the cluster.
resource "azurerm_kubernetes_cluster_extension" "flux" {
  name           = "flux"
  cluster_id     = azurerm_kubernetes_cluster.main.id
  extension_type = "microsoft.flux"
}

resource "azurerm_kubernetes_flux_configuration" "apps" {
  name       = "apps"
  cluster_id = azurerm_kubernetes_cluster.main.id
  namespace  = "flux-apps"
  scope      = "cluster"

  git_repository {
    url                      = var.gitops_repository
    reference_type           = "branch"
    reference_value          = "main"
    sync_interval_in_seconds = 60
  }

  # The first try can fail because images arrive just after the cluster.
  dynamic "kustomizations" {
    for_each = var.apps
    content {
      name                       = kustomizations.key
      path                       = "./gitops/apps/${kustomizations.key}"
      wait                       = true
      garbage_collection_enabled = true
      sync_interval_in_seconds   = 120
      retry_interval_in_seconds  = 60
      timeout_in_seconds         = 180

      post_build {
        substitute = merge({ registry = var.registry_login_server }, kustomizations.value)
      }
    }
  }

  depends_on = [azurerm_kubernetes_cluster_extension.flux]
}
