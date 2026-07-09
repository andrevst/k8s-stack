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

# ---- Grafana external database (ARCHITECTURE 8.5) --------------------------
variable "enable_grafana_db" {
  description = "Provision the Aurora Serverless v2 Postgres cluster backing Grafana"
  type        = bool
  default     = true
}

variable "vpc_id" {
  description = "VPC hosting the Grafana database (from the network module)"
  type        = string
  default     = null
}

variable "private_subnet_ids" {
  description = "Private subnet ids for the Grafana DB subnet group (from the network module)"
  type        = list(string)
  default     = []
}

variable "cluster_security_group_id" {
  description = "EKS cluster security group allowed to reach Postgres (from the eks module)"
  type        = string
  default     = null
}

variable "grafana_db_min_acu" {
  description = "Aurora Serverless v2 minimum capacity (ACUs). Grafana metadata is small; keep the floor low."
  type        = number
  default     = 0.5
}

variable "grafana_db_max_acu" {
  description = "Aurora Serverless v2 maximum capacity (ACUs)"
  type        = number
  default     = 4
}

variable "grafana_db_instance_count" {
  description = "Number of Aurora instances. Use 2 in production for multi-AZ failover (NFR-2)."
  type        = number
  default     = 1
}

variable "grafana_db_backup_retention_days" {
  description = "Automated backup retention for the Grafana database"
  type        = number
  default     = 7
}

variable "grafana_db_deletion_protection" {
  description = "Protect the Grafana database from deletion. Keep true in production."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Base tags"
  type        = map(string)
  default     = {}
}
