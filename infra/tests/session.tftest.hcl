# These tests use fake providers, so they need no Azure account.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "00000000-0000-0000-0000-000000000001"
      object_id = "00000000-0000-0000-0000-000000000002"
    }
  }
}
mock_provider "random" {}

run "practice_uses_one_region" {
  command = plan
  variables {
    size    = "practice"
    regions = ["eastus2"]
  }
  assert {
    condition     = length(azurerm_resource_group.main) == 1
    error_message = "A practice session must use one region."
  }
}

run "demo_uses_two_regions" {
  command = plan
  variables {
    size    = "demo"
    regions = ["eastus2", "centralus"]
  }
  assert {
    condition     = length(module.aks) == 2 && length(azurerm_log_analytics_workspace.main) == 2
    error_message = "A demo session must have a cluster and a workspace in each region."
  }
  assert {
    condition     = length(azurerm_monitor_scheduled_query_rules_alert_v2.orders_failing) == 2 && length(azurerm_federated_identity_credential.app) == 6
    error_message = "Each region needs its own alert rule and sign-in for each app."
  }
}

run "groups_carry_the_cleanup_tag" {
  command = plan
  variables {
    size    = "practice"
    regions = ["eastus2"]
  }
  assert {
    condition     = azurerm_resource_group.main["eastus2"].tags["project"] == "incident-assistant"
    error_message = "The cleanup script finds groups by the project tag."
  }
}

run "unknown_size_is_refused" {
  command = plan
  variables {
    size    = "huge"
    regions = ["eastus2"]
  }
  expect_failures = [var.size]
}

run "one_problem_sends_one_alert" {
  command = plan
  variables {
    size    = "practice"
    regions = ["eastus2"]
  }
  assert {
    condition     = azurerm_monitor_scheduled_query_rules_alert_v2.orders_failing["eastus2"].auto_mitigation_enabled
    error_message = "Without auto-mitigation the rule fires again every minute."
  }
}

run "ai_services_refuse_keys" {
  command = plan
  module {
    source = "./modules/ai"
  }
  variables {
    name                  = "eastus2-abc123"
    location              = "eastus2"
    resource_group_name   = "rg"
    worker_principal_id   = "00000000-0000-0000-0000-000000000003"
    pipeline_principal_id = "00000000-0000-0000-0000-000000000002"
    tags                  = {}
    models = {
      diagnosis  = { name = "a", version = "1", capacity = 10 }
      embeddings = { name = "b", version = "1", capacity = 10 }
    }
  }
  assert {
    condition     = !azurerm_cognitive_account.main.local_auth_enabled && !azurerm_search_service.main.local_authentication_enabled
    error_message = "The model and the search must only accept identities."
  }
}
