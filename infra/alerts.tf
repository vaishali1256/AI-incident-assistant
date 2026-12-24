# One pipeline, in the primary region, serves the alerts of every region.
module "alert_pipeline" {
  source = "./modules/alert-pipeline"

  name                       = local.names[var.regions[0]]
  suffix                     = local.suffix
  location                   = var.regions[0]
  resource_group_name        = azurerm_resource_group.main[var.regions[0]].name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  allowed_subnet_ids         = { for region, network in module.network : region => network.nodes_subnet_id }
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main[var.regions[0]].id
  alert_app_client_id        = var.alert_app_client_id
  alert_app_object_id        = var.alert_app_object_id
  pipeline_principal_id      = data.azurerm_client_config.current.object_id
  tags                       = local.tags
}

# Lets each app's Kubernetes account, in these clusters only, use its identity.
resource "azurerm_federated_identity_credential" "app" {
  for_each = { for pair in setproduct(var.regions, ["worker", "web", "runner"]) :
  "${pair[0]}-${pair[1]}" => { region = pair[0], app = pair[1] } }

  name                      = each.key
  user_assigned_identity_id = module.alert_pipeline.app_identities[each.value.app].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = module.aks[each.value.region].oidc_issuer_url
  subject                   = "system:serviceaccount:assistant:${each.value.app}"
}

# KEDA is part of AKS and runs under this fixed account.
resource "azurerm_federated_identity_credential" "scaler" {
  for_each = module.aks

  name                      = "${each.key}-scaler"
  user_assigned_identity_id = module.alert_pipeline.app_identities["scaler"].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = each.value.oidc_issuer_url
  subject                   = "system:serviceaccount:kube-system:keda-operator"
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "orders_failing" {
  for_each = azurerm_resource_group.main

  name                = "orders-failing-${local.names[each.key]}"
  display_name        = "Shop orders are failing in ${each.key}"
  description         = "More than five orders failed within five minutes."
  location            = each.value.location
  resource_group_name = each.value.name
  scopes              = [azurerm_log_analytics_workspace.main[each.key].id]
  severity            = 1
  tags                = local.tags

  evaluation_frequency = "PT1M"
  window_duration      = "PT5M"

  # One alert for one problem: it fires once, then again only after resolving.
  auto_mitigation_enabled = true

  # The log table is empty when the rule is created.
  skip_query_validation = true

  criteria {
    query                   = <<-KQL
      ContainerLogV2
      | where PodNamespace == "shop"
      | where tostring(LogMessage) has "order_failed"
    KQL
    time_aggregation_method = "Count"
    operator                = "GreaterThan"
    threshold               = 5
  }

  action {
    action_groups = [module.alert_pipeline.action_group_id]

    # Travels with the alert, so the assistant knows where to look.
    custom_properties = {
      region    = each.key
      cluster   = module.aks[each.key].name
      namespace = "shop"
      workspace = azurerm_log_analytics_workspace.main[each.key].workspace_id
    }
  }
}
