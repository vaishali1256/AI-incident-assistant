output "network_id" {
  description = "Virtual network ID."
  value       = azurerm_virtual_network.main.id
}

# Waits for the security group, so nothing joins an unprotected subnet.
output "nodes_subnet_id" {
  description = "Subnet for the Kubernetes nodes."
  value       = azurerm_subnet_network_security_group_association.nodes.subnet_id
}
