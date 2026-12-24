variable "name" {
  description = "Region and session suffix, used in resource names."
  type        = string
}

variable "suffix" {
  description = "Session suffix alone, for the storage account's short name."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for the pipeline."
  type        = string
}

variable "tenant_id" {
  description = "Entra ID tenant that signs callers in."
  type        = string
}

variable "allowed_subnet_ids" {
  description = "Cluster subnets, by region, that can reach the incident records."
  type        = map(string)
}

variable "log_analytics_workspace_id" {
  description = "Workspace that receives the function's logs."
  type        = string
}

variable "alert_app_client_id" {
  description = "Client ID of the app registration that protects the function."
  type        = string
}

variable "alert_app_object_id" {
  description = "Object ID of the same app registration."
  type        = string
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
}

variable "pipeline_principal_id" {
  description = "Identity of GitHub Actions, which sends the alerts of the load test."
  type        = string
}
