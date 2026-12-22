# These tests use fake providers, so they need no Azure account.
mock_provider "azurerm" {}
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
    condition     = length(azurerm_log_analytics_workspace.main) == 2
    error_message = "A demo session must have a workspace in each region."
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
