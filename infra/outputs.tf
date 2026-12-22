output "resource_groups" {
  description = "Resource group name in each region."
  value       = { for region, group in azurerm_resource_group.main : region => group.name }
}

output "log_analytics_workspaces" {
  description = "Log Analytics workspace name in each region."
  value       = { for region, workspace in azurerm_log_analytics_workspace.main : region => workspace.name }
}
