variable "name" {
  description = "Region and session suffix, used in resource names."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group for the network."
  type        = string
}

variable "address_space" {
  description = "A /16 range. Regions must not overlap, so they can be connected later."
  type        = string
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
}
