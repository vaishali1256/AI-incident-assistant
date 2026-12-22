provider "azurerm" {
  # Resource providers are registered once, by scripts/bootstrap.sh.
  resource_provider_registrations = "none"
  storage_use_azuread             = true

  # Every session must leave nothing behind, so soft-deleted resources are
  # purged. A permanent production environment would not do this.
  features {
    application_insights {
      disable_generated_rule = true
    }
    cognitive_account {
      purge_soft_delete_on_destroy = true
    }
    key_vault {
      purge_soft_delete_on_destroy    = true
      recover_soft_deleted_key_vaults = false
    }
    log_analytics_workspace {
      permanently_delete_on_destroy = true
    }
    resource_group {
      # Azure can add resources of its own to a group. Do not let them block
      # the end of a session.
      prevent_deletion_if_contains_resources = false
    }
  }
}
