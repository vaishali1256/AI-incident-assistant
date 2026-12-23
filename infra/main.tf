data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

locals {
  suffix = random_string.suffix.result
  names  = { for region in var.regions : region => "${region}-${local.suffix}" }

  tags = {
    project    = "incident-assistant"
    size       = var.size
    managed-by = "terraform"
  }
}

resource "azurerm_resource_group" "main" {
  for_each = toset(var.regions)

  name     = "rg-aia-${var.size}-${local.names[each.key]}"
  location = each.key
  tags     = local.tags
}

resource "azurerm_log_analytics_workspace" "main" {
  for_each = azurerm_resource_group.main

  name                = "log-aia-${local.names[each.key]}"
  location            = each.value.location
  resource_group_name = each.value.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 1 # A runaway log cannot become a large bill.
  tags                = local.tags
}

# One registry serves every region. Image pulls use Azure identities only.
resource "azurerm_container_registry" "main" {
  name                = "craia${local.suffix}"
  location            = var.regions[0]
  resource_group_name = azurerm_resource_group.main[var.regions[0]].name
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}

module "network" {
  source   = "./modules/network"
  for_each = azurerm_resource_group.main

  name                = local.names[each.key]
  location            = each.value.location
  resource_group_name = each.value.name
  address_space       = "10.${10 + index(var.regions, each.key)}.0.0/16"
  tags                = local.tags
}

module "key_vault" {
  source   = "./modules/key-vault"
  for_each = azurerm_resource_group.main

  name                       = local.names[each.key]
  location                   = each.value.location
  resource_group_name        = each.value.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  allowed_subnet_id          = module.network[each.key].nodes_subnet_id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main[each.key].id
  tags                       = local.tags
}

module "aks" {
  source   = "./modules/aks"
  for_each = azurerm_resource_group.main

  name                       = local.names[each.key]
  location                   = each.value.location
  resource_group_name        = each.value.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  kubernetes_version         = var.kubernetes_version
  node_size                  = var.node_size
  node_count                 = var.node_count
  network_id                 = module.network[each.key].network_id
  nodes_subnet_id            = module.network[each.key].nodes_subnet_id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main[each.key].id
  registry_id                = azurerm_container_registry.main.id
  registry_login_server      = azurerm_container_registry.main.login_server
  gitops_repository          = var.gitops_repository
  tags                       = local.tags

  # Each folder in gitops/apps, and the values Flux fills into its files.
  apps = {
    hello = {}
    shop  = { version = var.app_versions.shop }
    assistant = merge(module.alert_pipeline.app_settings, module.ai.endpoints, {
      worker_version = var.app_versions.worker
      web_version    = var.app_versions.web
      runner_version = var.app_versions.runner
      tenant_id      = data.azurerm_client_config.current.tenant_id
      page_client_id = var.web_app_client_id
    })
  }
}
