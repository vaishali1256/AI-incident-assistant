variable "name" {
  description = "Region and session suffix, used in resource names."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for the AI services."
  type        = string
}

variable "models" {
  description = "Model behind each deployment, and its limit in thousands of tokens a minute."
  type = object({
    diagnosis  = object({ name = string, version = string, capacity = number })
    embeddings = object({ name = string, version = string, capacity = number })
  })
}

variable "worker_principal_id" {
  description = "Identity of the worker, which asks the model."
  type        = string
}

variable "pipeline_principal_id" {
  description = "Identity of the pipeline, which loads the runbooks."
  type        = string
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
}
