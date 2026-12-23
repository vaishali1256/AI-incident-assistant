# The AI model and the runbook search. Keys are turned off on both, so every
# caller needs an identity with a role.

resource "azurerm_cognitive_account" "main" {
  name                  = "ai-aia-${var.name}"
  custom_subdomain_name = "ai-aia-${var.name}"
  location              = var.location
  resource_group_name   = var.resource_group_name
  kind                  = "AIServices"
  sku_name              = "S0"
  local_auth_enabled    = false
  tags                  = var.tags
}

# The deployment names stay the same when the model behind them changes, so
# trying another model needs no change in the apps.
resource "azurerm_cognitive_deployment" "diagnosis" {
  name                   = "diagnosis"
  cognitive_account_id   = azurerm_cognitive_account.main.id
  version_upgrade_option = "NoAutoUpgrade" # A new version must pass the test first.

  model {
    format  = "OpenAI"
    name    = var.models.diagnosis.name
    version = var.models.diagnosis.version
  }

  # Thousands of tokens a minute. This is a limit, not a price.
  sku {
    name     = "GlobalStandard"
    capacity = var.models.diagnosis.capacity
  }
}

resource "azurerm_cognitive_deployment" "embeddings" {
  name                   = "embeddings"
  cognitive_account_id   = azurerm_cognitive_account.main.id
  version_upgrade_option = "NoAutoUpgrade"

  model {
    format  = "OpenAI"
    name    = var.models.embeddings.name
    version = var.models.embeddings.version
  }

  sku {
    name     = "GlobalStandard"
    capacity = var.models.embeddings.capacity
  }

  # Azure changes one deployment of an account at a time.
  depends_on = [azurerm_cognitive_deployment.diagnosis]
}

resource "azurerm_search_service" "main" {
  name                         = "srch-aia-${var.name}"
  location                     = var.location
  resource_group_name          = var.resource_group_name
  sku                          = "basic"
  replica_count                = 1
  partition_count              = 1
  local_authentication_enabled = false
  tags                         = var.tags
}

# --- Access ---

# The worker asks the model and reads the runbooks.
resource "azurerm_role_assignment" "worker_model" {
  scope                = azurerm_cognitive_account.main.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = var.worker_principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "worker_search" {
  scope                = azurerm_search_service.main.id
  role_definition_name = "Search Index Data Reader"
  principal_id         = var.worker_principal_id
  principal_type       = "ServicePrincipal"
}

# The pipeline loads the runbooks and scores the model.
resource "azurerm_role_assignment" "pipeline_model" {
  scope                = azurerm_cognitive_account.main.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = var.pipeline_principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "pipeline_search" {
  for_each = toset(["Search Service Contributor", "Search Index Data Contributor"])

  scope                = azurerm_search_service.main.id
  role_definition_name = each.key
  principal_id         = var.pipeline_principal_id
  principal_type       = "ServicePrincipal"
}
