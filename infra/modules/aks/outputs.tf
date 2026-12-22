output "id" {
  description = "Cluster ID."
  value       = azurerm_kubernetes_cluster.main.id
}

output "name" {
  description = "Cluster name."
  value       = azurerm_kubernetes_cluster.main.name
}

output "oidc_issuer_url" {
  description = "Used to connect pod identities to Azure from phase 3."
  value       = azurerm_kubernetes_cluster.main.oidc_issuer_url
}
