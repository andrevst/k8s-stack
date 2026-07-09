variable "cluster_name" {
  description = "Cluster short name (module tags subnets for the <name>-cluster EKS cluster)"
  type        = string
}

variable "environment" {
  description = "Environment name (nonproduction, production)"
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

variable "az_count" {
  description = "Number of AZs to span. LGTM replication factor 3 wants three (NFR-2)."
  type        = number
  default     = 3
}

variable "single_nat_gateway" {
  description = "One NAT gateway total (cheaper, nonprod) instead of one per AZ (HA, prod)"
  type        = bool
  default     = false
}

variable "interface_endpoints" {
  description = "AWS services to expose as interface endpoints inside the VPC"
  type        = list(string)
  default     = ["ecr.api", "ecr.dkr", "sts", "ec2", "eks", "sqs", "elasticloadbalancing"]
}

variable "tags" {
  description = "Base tags applied to all resources"
  type        = map(string)
  default     = {}
}
