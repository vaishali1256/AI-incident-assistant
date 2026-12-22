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
