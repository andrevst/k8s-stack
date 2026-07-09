variable "region" {
  type    = string
  default = "us-east-1"
}

variable "account_id" {
  type = string
}

variable "environment" {
  type    = string
  default = "production"
}

variable "cluster_name" {
  type    = string
  default = "obs-prod"
}

variable "kubernetes_version" {
  type    = string
  default = "1.35"
}

variable "vpc_cidr" {
  description = "CIDR for the observability VPC. Distinct from nonproduction; must not overlap monitored-account VPCs if peering/TGW is ever used."
  type        = string
  default     = "10.65.0.0/16"
}

variable "dns_zone_name" {
  description = "Private hosted zone for platform endpoints"
  type        = string
  default     = "obs.internal"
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
