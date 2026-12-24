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

output "app_identities" {
  description = "Azure identity of each app in the cluster."
  value = { for app, identity in azurerm_user_assigned_identity.app : app => {
    id           = identity.id
    client_id    = identity.client_id
    principal_id = identity.principal_id
  } }
}

output "app_settings" {
  description = "Values Flux fills into the assistant's Kubernetes files."
  value = merge(
    { for app, identity in azurerm_user_assigned_identity.app : "${app}_client_id" => identity.client_id },
    {
      servicebus_name      = azurerm_servicebus_namespace.main.name
      servicebus_namespace = local.servicebus_host
      servicebus_queue     = azurerm_servicebus_queue.alerts.name
      cosmos_endpoint      = azurerm_cosmosdb_account.main.endpoint
    }
  )
}

output "queue" {
  description = "The alert queue, for monitoring and the load test."
  value = {
    namespace_id = azurerm_servicebus_namespace.main.id
    host         = local.servicebus_host
    id           = azurerm_servicebus_queue.alerts.id
    name         = azurerm_servicebus_queue.alerts.name
  }
}
