variable "cluster_name" {
  description = "Cluster name, used to prefix bucket and role names"
  type        = string
}

variable "environment" {
  description = "Environment name (nonproduction, production)"
  type        = string
}

variable "oidc_provider_arn" {
  description = "IAM OIDC provider ARN from the eks module (for IRSA)"
  type        = string
}

variable "oidc_provider_url" {
  description = "IAM OIDC provider URL without scheme from the eks module"
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key ARN for SSE-KMS on the telemetry buckets. Leave null to use SSE-S3."
  type        = string
  default     = null
}

# Per-signal lifecycle. Defaults follow ARCHITECTURE 7.3 and the FinOps
# retention tiers. Tune per environment; production retention can be longer.
variable "metrics_ia_transition_days" {
  description = "Days before Mimir blocks transition to S3 Infrequent Access"
  type        = number
  default     = 30
}

variable "metrics_expiration_days" {
  description = "Days before Mimir blocks expire (default ~13 months)"
  type        = number
  default     = 395
}

variable "logs_expiration_days" {
  description = "Days before Loki chunks expire"
  type        = number
  default     = 30
}

variable "traces_expiration_days" {
  description = "Days before Tempo traces expire"
  type        = number
  default     = 14
}

variable "namespaces" {
  description = "Kubernetes namespaces hosting each component's service account, for IRSA trust"
  type        = map(string)
  default = {
    mimir = "mimir"
    loki  = "loki"
    tempo = "tempo"
  }
}

variable "service_accounts" {
  description = "Service account names per component (Helm chart defaults)"
  type        = map(string)
  default = {
    mimir = "mimir"
    loki  = "loki"
    tempo = "tempo"
  }
}

variable "tags" {
  description = "Base tags"
  type        = map(string)
  default     = {}
}
