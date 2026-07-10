variable "cluster_name" {
  description = "Cluster short name (module tags subnets for the <name>-cluster EKS cluster)"
  type        = string
}

variable "region" {
  description = "AWS region, used for VPC endpoint service names"
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR for the observability VPC"
  type        = string
  default     = "10.64.0.0/16"
}

variable "single_nat_gateway" {
  description = "One NAT gateway total (cheaper, nonprod) instead of one per AZ (HA, prod)"
  type        = bool
  default     = false
}
