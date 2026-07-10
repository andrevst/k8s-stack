# Auto-loaded by terraform. Only values without a sensible default live here;
# region, cluster name, VPC CIDR, and DNS zone default in variables.tf.
account_id = "000000000000" # REPLACE with the observability account id

# Cluster access. IAM Identity Center permission-set role ARNs (ADR-6).
access_platform_admin = []
access_engineer       = []
access_viewer         = []
