variable "region" {
  type    = string
  default = "us-east-1"
}

variable "account_id" {
  type = string
}

variable "environment" {
  type    = string
  default = "nonproduction"
}

variable "cluster_name" {
  type    = string
  default = "obs-nonprod"
}

variable "kubernetes_version" {
  type    = string
  default = "1.35"
}

variable "vpc_cidr" {
  description = "CIDR for the observability VPC. Must not overlap monitored-account VPCs if peering/TGW is ever used (PrivateLink does not care)."
  type        = string
  default     = "10.64.0.0/16"
}

variable "dns_zone_name" {
  description = "Private hosted zone for platform endpoints"
  type        = string
  default     = "nonprod.obs.internal"
}

variable "access_platform_admin" {
  description = "Principal ARNs with full cluster admin"
  type        = list(string)
  default     = []
}

variable "access_engineer" {
  description = "Principal ARNs with namespaced edit"
  type        = list(string)
  default     = []
}

variable "access_viewer" {
  description = "Principal ARNs with read-only access"
  type        = list(string)
  default     = []
}
