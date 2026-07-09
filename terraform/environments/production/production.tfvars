region             = "us-east-1"
account_id         = "000000000000" # REPLACE with the observability account id
environment        = "production"
cluster_name       = "obs-prod"
kubernetes_version = "1.35"

vpc_cidr      = "10.65.0.0/16"
dns_zone_name = "obs.internal"

# Cluster access. IAM Identity Center permission-set role ARNs (ADR-6).
access_platform_admin = []
access_engineer       = []
access_viewer         = []
