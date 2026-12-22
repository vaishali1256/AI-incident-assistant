variable "size" {
  description = "Session size: practice (one region) or demo (two regions)."
  type        = string

  validation {
    condition     = contains(["practice", "demo"], var.size)
    error_message = "size must be practice or demo."
  }
}

variable "regions" {
  description = "Azure regions to deploy to. The first one is the primary."
  type        = list(string)

  validation {
    condition     = length(var.regions) > 0 && length(var.regions) == length(distinct(var.regions))
    error_message = "Give at least one region, with no duplicates."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes minor version. Check Azure's support calendar before changing it."
  type        = string
  default     = "1.36"
}

variable "node_size" {
  description = "Azure machine size for the Kubernetes nodes."
  type        = string
  default     = "Standard_D2s_v5"
}

variable "node_count" {
  description = "Nodes in each region. Three gives one in each zone."
  type        = number
  default     = 3

  validation {
    condition     = var.node_count >= 3 && var.node_count <= 6
    error_message = "node_count must be from 3 to 6."
  }
}

variable "gitops_repository" {
  description = "Public Git repository that Flux installs apps from."
  type        = string
  default     = "https://github.com/vaishali1256/AI-incident-assistant"
}
