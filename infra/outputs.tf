output "resource_groups" {
  description = "Resource group name in each region."
  value       = { for region, group in azurerm_resource_group.main : region => group.name }
}

output "log_analytics_workspaces" {
  description = "Log Analytics workspace name in each region."
  value       = { for region, workspace in azurerm_log_analytics_workspace.main : region => workspace.name }
}

output "clusters" {
  description = "Cluster name, group and ID in each region."
  value = { for region, cluster in module.aks : region => {
    id             = cluster.id
    name           = cluster.name
    resource_group = azurerm_resource_group.main[region].name
  } }
}

output "registry" {
  description = "Container registry name."
  value       = azurerm_container_registry.main.name
}

output "intake" {
  description = "Function app that receives alerts."
  value = merge(module.alert_pipeline.function_app, {
    resource_group = azurerm_resource_group.main[var.regions[0]].name
  })
}

output "ai" {
  description = "Addresses of the model and the runbook search."
  value       = module.ai.endpoints
}

output "load_test" {
  description = "Where the load test sends its alerts and reads the results."
  value = {
    namespace  = module.alert_pipeline.queue.host
    queue      = module.alert_pipeline.queue.name
    queue_id   = module.alert_pipeline.queue.id
    workspaces = [for workspace in azurerm_log_analytics_workspace.main : workspace.workspace_id]
    context = {
      region    = var.regions[0]
      cluster   = module.aks[var.regions[0]].name
      namespace = "shop"
      workspace = azurerm_log_analytics_workspace.main[var.regions[0]].workspace_id
    }
  }
}
