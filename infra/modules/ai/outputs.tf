output "endpoints" {
  description = "Addresses of the model and the search."
  value = {
    openai_endpoint = "https://${azurerm_cognitive_account.main.custom_subdomain_name}.openai.azure.com/openai/v1/"
    search_endpoint = "https://${azurerm_search_service.main.name}.search.windows.net"
  }
}
