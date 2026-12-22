resource "azurerm_key_vault" "main" {
  name                = "kv-aia-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tenant_id           = var.tenant_id
  sku_name            = "standard"
  tags                = var.tags

  # Azure roles decide who can read secrets.
  rbac_authorization_enabled = true

  # A permanent vault would turn purge protection on. Here it would stop
  # Session down from removing the vault completely.
  purge_protection_enabled   = false
  soft_delete_retention_days = 7

  # Only the cluster's subnet can reach the secrets.
  network_acls {
    default_action             = "Deny"
    bypass                     = "AzureServices"
    virtual_network_subnet_ids = [var.allowed_subnet_id]
  }
}

resource "azurerm_monitor_diagnostic_setting" "vault" {
  name                       = "audit"
  target_resource_id         = azurerm_key_vault.main.id
  log_analytics_workspace_id = var.log_analytics_workspace_id

  enabled_log {
    category = "AuditEvent"
  }
}
