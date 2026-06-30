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
  default = "1.30"
}

variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  type = list(string)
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
