variable "cluster_name" {
  description = "Name of the EKS cluster (without the -cluster suffix this module appends)"
  type        = string
}

variable "region" {
  description = "AWS region for the cluster"
  type        = string
}

variable "account_id" {
  description = "AWS account id hosting the observability cluster"
  type        = string
}

variable "environment" {
  description = "Environment name (nonproduction, production)"
  type        = string
}

variable "kubernetes_version" {
  description = "EKS control plane version"
  type        = string
  default     = "1.35"
}

variable "vpc_id" {
  description = "ID of the existing VPC for the observability cluster"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs (multi-AZ). All node and control plane ENIs live here; this is a private cluster."
  type        = list(string)
}

# The platform is single-purpose: Karpenter owns elastic and stateful capacity.
# A small managed node group exists only to host the bootstrap controllers
# (Karpenter itself, CoreDNS, ArgoCD) before Karpenter takes over. Keep it
# On-Demand and small. See ARCHITECTURE 7.2 and SCENARIO-NOTES 3.
variable "bootstrap_node_min_size" {
  description = "Min size of the bootstrap managed node group"
  type        = number
  default     = 2
}

variable "bootstrap_node_max_size" {
  description = "Max size of the bootstrap managed node group"
  type        = number
  default     = 4
}

variable "bootstrap_node_desired_size" {
  description = "Desired size of the bootstrap managed node group"
  type        = number
  default     = 2
}

variable "bootstrap_instance_types" {
  description = "Instance types for the bootstrap managed node group"
  type        = list(string)
  default     = ["m6i.large"]
}

variable "enable_karpenter" {
  description = "Provision Karpenter IAM, interruption queue, and node instance profile"
  type        = bool
  default     = true
}

variable "endpoint_public_access" {
  description = "Whether the EKS API endpoint is publicly reachable. Default false: reach the API over PrivateLink/VPN (ADR-9)."
  type        = bool
  default     = false
}

variable "public_access_cidrs" {
  description = "CIDRs allowed to reach the API endpoint when public access is enabled (break-glass allow-list)"
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Base tags applied to all resources"
  type        = map(string)
  default     = {}
}
