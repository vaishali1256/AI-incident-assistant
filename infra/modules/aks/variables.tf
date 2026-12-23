variable "name" {
  description = "Region and session suffix, used in resource names."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for the cluster."
  type        = string
}

variable "kubernetes_version" {
  description = "Kubernetes minor version. Azure picks the newest patch."
  type        = string
}

variable "node_size" {
  description = "Azure machine size for the nodes."
  type        = string
}

variable "node_count" {
  description = "Number of nodes. Three gives one in each zone."
  type        = number
}

variable "tenant_id" {
  description = "Entra ID tenant that signs users in."
  type        = string
}

variable "network_id" {
  description = "Virtual network the cluster may manage."
  type        = string
}

variable "nodes_subnet_id" {
  description = "Subnet for the nodes."
  type        = string
}

variable "log_analytics_workspace_id" {
  description = "Workspace that receives the logs."
  type        = string
}

variable "registry_id" {
  description = "Container registry the nodes may pull from."
  type        = string
}

variable "registry_login_server" {
  description = "Registry address, filled into the app files by Flux."
  type        = string
}

variable "gitops_repository" {
  description = "Public Git repository that Flux installs apps from."
  type        = string
}

variable "apps" {
  description = "Folders in gitops/apps to install, with the values to fill into each."
  type        = map(map(string))
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
}
