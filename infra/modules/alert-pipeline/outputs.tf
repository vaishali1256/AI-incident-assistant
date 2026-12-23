output "action_group_id" {
  description = "Alert rules send their alerts here."
  value       = azurerm_monitor_action_group.intake.id
}

output "function_app" {
  description = "Function app name and address."
  value = {
    name = azurerm_function_app_flex_consumption.intake.name
    host = azurerm_function_app_flex_consumption.intake.default_hostname
  }
}

output "worker_identity" {
  description = "Identity the worker pods use."
  value = {
    id           = azurerm_user_assigned_identity.worker.id
    client_id    = azurerm_user_assigned_identity.worker.client_id
    principal_id = azurerm_user_assigned_identity.worker.principal_id
  }
}

output "worker_settings" {
  description = "Values Flux fills into the worker's Kubernetes files."
  value = {
    worker_client_id     = azurerm_user_assigned_identity.worker.client_id
    servicebus_namespace = local.servicebus_host
    servicebus_queue     = azurerm_servicebus_queue.alerts.name
    cosmos_endpoint      = azurerm_cosmosdb_account.main.endpoint
  }
}
