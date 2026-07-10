variable "cluster_name" {
  description = "Cluster short name, used to prefix IAM role names"
  type        = string
}

variable "vpc_id" {
  description = "VPC to associate the private hosted zone with"
  type        = string
}

variable "zone_name" {
  description = "Private hosted zone name for platform endpoints (Grafana, Headlamp, OTLP ingest)"
  type        = string
  default     = "obs.internal"
}

variable "oidc_provider_arn" {
  description = "IAM OIDC provider ARN from the eks module (for IRSA)"
  type        = string
}

variable "oidc_provider_url" {
  description = "IAM OIDC provider URL without scheme from the eks module"
  type        = string
}
