module "ai" {
  source = "./modules/ai"

  name                  = local.names[var.regions[0]]
  location              = var.regions[0]
  resource_group_name   = azurerm_resource_group.main[var.regions[0]].name
  models                = var.ai_models
  worker_principal_id   = module.alert_pipeline.app_identities["worker"].principal_id
  pipeline_principal_id = data.azurerm_client_config.current.object_id
  tags                  = local.tags
}

# Evidence for a diagnosis comes from the workspace of the region that alerted.
resource "azurerm_role_assignment" "worker_logs" {
  for_each = azurerm_log_analytics_workspace.main

  scope                = each.value.id
  role_definition_name = "Log Analytics Reader"
  principal_id         = module.alert_pipeline.app_identities["worker"].principal_id
  principal_type       = "ServicePrincipal"
}
