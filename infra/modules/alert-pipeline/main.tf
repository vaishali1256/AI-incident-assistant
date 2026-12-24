# Azure Monitor -> function -> queue -> worker -> incident record.
# No step uses a password or key: shared keys are turned off on every service.

resource "azurerm_servicebus_namespace" "main" {
  name                = "sb-aia-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Standard" # The cheapest tier with duplicate detection.
  local_auth_enabled  = false
  minimum_tls_version = "1.2"
  tags                = var.tags
}

resource "azurerm_servicebus_queue" "alerts" {
  name         = "alerts"
  namespace_id = azurerm_servicebus_namespace.main.id

  # Drops a repeat that arrives within the window. The database also refuses
  # repeats, so one that arrives later still cannot create a second incident.
  requires_duplicate_detection            = true
  duplicate_detection_history_time_window = "PT10M"

  # A diagnosis can take minutes when the model is busy, so the lock is as long
  # as Azure allows. After ten tries the message is set aside, not lost.
  lock_duration                        = "PT5M"
  max_delivery_count                   = 10
  dead_lettering_on_message_expiration = true
  default_message_ttl                  = "P1D"
}

# --- Incident records ---

resource "azurerm_cosmosdb_account" "main" {
  name                = "cosmos-aia-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  offer_type          = "Standard"
  tags                = var.tags

  local_authentication_enabled = false
  minimal_tls_version          = "Tls12"

  # Only the cluster subnets can reach the data.
  is_virtual_network_filter_enabled = true
  dynamic "virtual_network_rule" {
    for_each = var.allowed_subnet_ids
    content {
      id = virtual_network_rule.value
    }
  }

  # Pay for each request, and nothing while idle.
  capabilities {
    name = "EnableServerless"
  }

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = var.location
    failover_priority = 0
  }
}

resource "azurerm_cosmosdb_sql_database" "main" {
  name                = "assistant"
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.main.name
}

resource "azurerm_cosmosdb_sql_container" "incidents" {
  name                = "incidents"
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.main.name
  database_name       = azurerm_cosmosdb_sql_database.main.name
  partition_key_paths = ["/id"]
}

# One document for each decision, kept apart from the incidents: the worker,
# which reads text from logs, has no permission here and cannot fake an approval.
resource "azurerm_cosmosdb_sql_container" "approvals" {
  name                = "approvals"
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.main.name
  database_name       = azurerm_cosmosdb_sql_database.main.name
  partition_key_paths = ["/id"]
}

# --- Access for the apps in the cluster ---

locals {
  containers = {
    incidents = azurerm_cosmosdb_sql_container.incidents.name
    approvals = azurerm_cosmosdb_sql_container.approvals.name
  }

  # Cosmos DB has its own roles for data. These two are built in.
  cosmos_roles = {
    read  = "00000000-0000-0000-0000-000000000001"
    write = "00000000-0000-0000-0000-000000000002"
  }

  # What each app may do with the records. Nothing else has access.
  record_access = {
    worker-incidents = { app = "worker", container = "incidents", role = "write" }
    web-incidents    = { app = "web", container = "incidents", role = "read" }
    web-approvals    = { app = "web", container = "approvals", role = "write" }
    runner-approvals = { app = "runner", container = "approvals", role = "write" }
  }
}

resource "azurerm_user_assigned_identity" "app" {
  for_each = toset(["worker", "web", "runner", "scaler"])

  name                = "id-${each.key}-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_role_assignment" "worker_reads_queue" {
  scope                = azurerm_servicebus_queue.alerts.id
  role_definition_name = "Azure Service Bus Data Receiver"
  principal_id         = azurerm_user_assigned_identity.app["worker"].principal_id
  principal_type       = "ServicePrincipal"
}

# KEDA uses this identity to read how many alerts are waiting. Azure counts that
# as managing the queue, and only this role allows it.
resource "azurerm_role_assignment" "scaler_reads_queue_length" {
  scope                = azurerm_servicebus_namespace.main.id
  role_definition_name = "Azure Service Bus Data Owner"
  principal_id         = azurerm_user_assigned_identity.app["scaler"].principal_id
  principal_type       = "ServicePrincipal"
}

# The load test runs in GitHub Actions and puts its alerts on the queue.
resource "azurerm_role_assignment" "load_test_sends" {
  scope                = azurerm_servicebus_queue.alerts.id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = var.pipeline_principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_cosmosdb_sql_role_assignment" "app" {
  for_each = local.record_access

  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.main.name
  role_definition_id  = "${azurerm_cosmosdb_account.main.id}/sqlRoleDefinitions/${local.cosmos_roles[each.value.role]}"
  principal_id        = azurerm_user_assigned_identity.app[each.value.app].principal_id
  scope               = "${azurerm_cosmosdb_account.main.id}/dbs/${azurerm_cosmosdb_sql_database.main.name}/colls/${local.containers[each.value.container]}"
}

# --- Intake function ---

resource "azurerm_user_assigned_identity" "intake" {
  name                = "id-intake-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_role_assignment" "intake_sends" {
  scope                = azurerm_servicebus_queue.alerts.id
  role_definition_name = "Azure Service Bus Data Sender"
  principal_id         = azurerm_user_assigned_identity.intake.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_storage_account" "intake" {
  name                            = "stintake${var.suffix}"
  location                        = var.location
  resource_group_name             = var.resource_group_name
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  tags                            = var.tags
}

resource "azurerm_storage_container" "code" {
  name               = "code"
  storage_account_id = azurerm_storage_account.intake.id
}

# The Functions host keeps locks and its own files here, which needs Owner.
resource "azurerm_role_assignment" "intake_storage" {
  scope                = azurerm_storage_account.intake.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_user_assigned_identity.intake.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_application_insights" "intake" {
  name                = "appi-intake-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  workspace_id        = var.log_analytics_workspace_id
  application_type    = "web"
  tags                = var.tags
}

resource "azurerm_service_plan" "intake" {
  name                = "asp-intake-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption: scales to zero.
  tags                = var.tags
}

resource "azurerm_function_app_flex_consumption" "intake" {
  name                = "func-intake-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  service_plan_id     = azurerm_service_plan.intake.id
  https_only          = true
  tags                = var.tags

  runtime_name           = "python"
  runtime_version        = "3.13"
  instance_memory_in_mb  = 2048
  maximum_instance_count = 40

  webdeploy_publish_basic_authentication_enabled = false

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.intake.primary_blob_endpoint}${azurerm_storage_container.code.name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.intake.id

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.intake.id]
  }

  app_settings = {
    AzureWebJobsStorage__accountName = azurerm_storage_account.intake.name
    AzureWebJobsStorage__credential  = "managedidentity"
    AzureWebJobsStorage__clientId    = azurerm_user_assigned_identity.intake.client_id
    IDENTITY_CLIENT_ID               = azurerm_user_assigned_identity.intake.client_id
    SERVICEBUS_NAMESPACE             = local.servicebus_host
    SERVICEBUS_QUEUE                 = azurerm_servicebus_queue.alerts.name
    ALLOWED_CALLER                   = local.azure_monitor_app_id
  }

  site_config {
    application_insights_connection_string = azurerm_application_insights.intake.connection_string
  }

  # Azure checks the token before the code runs. Only Azure Monitor's own
  # application may call, with a token made for this project's app registration.
  auth_settings_v2 {
    auth_enabled           = true
    require_authentication = true
    unauthenticated_action = "Return401"
    default_provider       = "azureactivedirectory"

    active_directory_v2 {
      client_id            = var.alert_app_client_id
      tenant_auth_endpoint = "https://login.microsoftonline.com/${var.tenant_id}/v2.0"
      allowed_audiences    = [var.alert_app_client_id, "api://${var.alert_app_client_id}"]
      allowed_applications = [local.azure_monitor_app_id]
    }

    login {
      token_store_enabled = false
    }
  }

  depends_on = [azurerm_role_assignment.intake_storage]
}

locals {
  servicebus_host = "${azurerm_servicebus_namespace.main.name}.servicebus.windows.net"

  # Microsoft's own ID for "AzNS AAD Webhook". It is the same in every tenant.
  azure_monitor_app_id = "461e8683-5575-4561-ac7f-899cc907d62a"
}

# Tells Azure Monitor where to send alerts, and to sign in when it does.
resource "azurerm_monitor_action_group" "intake" {
  name                = "ag-intake-${var.name}"
  resource_group_name = var.resource_group_name
  short_name          = "aia-intake"
  tags                = var.tags

  webhook_receiver {
    name                    = "intake"
    service_uri             = "https://${azurerm_function_app_flex_consumption.intake.default_hostname}/api/alerts"
    use_common_alert_schema = true

    aad_auth {
      object_id      = var.alert_app_object_id
      identifier_uri = "api://${var.alert_app_client_id}"
      tenant_id      = var.tenant_id
    }
  }
}
