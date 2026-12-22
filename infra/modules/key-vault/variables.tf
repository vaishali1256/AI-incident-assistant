variable "name" {
  description = "Region and session suffix. The full vault name is limited to 24 characters."
  type        = string

  validation {
    condition     = length(var.name) <= 17
    error_message = "name must be 17 characters or fewer."
  }
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for the vault."
  type        = string
}

variable "tenant_id" {
  description = "Entra ID tenant that signs users in."
  type        = string
}

variable "allowed_subnet_id" {
  description = "The only subnet that can reach the vault."
  type        = string
}

variable "log_analytics_workspace_id" {
  description = "Workspace that receives the audit log."
  type        = string
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
}
