terraform {
  required_version = "~> 1.17"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  # The storage account is created for each session, so its name is passed in
  # by scripts/tf-init.sh rather than written here.
  backend "azurerm" {}
}
