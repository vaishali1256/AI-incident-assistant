# Phase 1 creates one resource group and one Log Analytics workspace per region.
# The workspace costs nothing while empty, and it proves that a soft-deleted
# service is really gone after a session.

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

locals {
  suffix = random_string.suffix.result

  tags = {
    project    = "incident-assistant"
    size       = var.size
    managed-by = "terraform"
  }
}

resource "azurerm_resource_group" "main" {
  for_each = toset(var.regions)

  name     = "rg-aia-${var.size}-${each.key}-${local.suffix}"
  location = each.key
  tags     = local.tags
}

resource "azurerm_log_analytics_workspace" "main" {
  for_each = azurerm_resource_group.main

  name                = "log-aia-${each.key}-${local.suffix}"
  location            = each.value.location
  resource_group_name = each.value.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 1
  tags                = local.tags
}
