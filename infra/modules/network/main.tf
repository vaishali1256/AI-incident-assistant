# One virtual network per region. Pods get addresses from a separate overlay
# range, so the node subnet only needs room for nodes.

resource "azurerm_virtual_network" "main" {
  name                = "vnet-aia-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = [var.address_space]
  tags                = var.tags
}

resource "azurerm_subnet" "nodes" {
  name                            = "snet-nodes"
  resource_group_name             = var.resource_group_name
  virtual_network_name            = azurerm_virtual_network.main.name
  address_prefixes                = [cidrsubnet(var.address_space, 6, 0)] # /22
  default_outbound_access_enabled = false

  # Lets the firewalls of these services accept traffic from this subnet only.
  service_endpoint {
    service = "Microsoft.KeyVault"
  }

  service_endpoint {
    service = "Microsoft.AzureCosmosDB"
  }
}

# Used by private endpoints from phase 7. Reserved now so addresses never move.
resource "azurerm_subnet" "private_endpoints" {
  name                              = "snet-private-endpoints"
  resource_group_name               = var.resource_group_name
  virtual_network_name              = azurerm_virtual_network.main.name
  address_prefixes                  = [cidrsubnet(var.address_space, 8, 4)] # /24
  default_outbound_access_enabled   = false
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled"
}

# The built-in rules already block traffic from the internet. Rules for the
# web page and private endpoints are added in the phases that need them.
resource "azurerm_network_security_group" "main" {
  for_each = toset(["nodes", "private-endpoints"])

  name                = "nsg-${each.key}-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_subnet_network_security_group_association" "nodes" {
  subnet_id                 = azurerm_subnet.nodes.id
  network_security_group_id = azurerm_network_security_group.main["nodes"].id
}

resource "azurerm_subnet_network_security_group_association" "private_endpoints" {
  subnet_id                 = azurerm_subnet.private_endpoints.id
  network_security_group_id = azurerm_network_security_group.main["private-endpoints"].id
}
