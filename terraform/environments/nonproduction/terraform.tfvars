# Auto-loaded by terraform. Only values without a sensible default live here;
# region, cluster name, VPC CIDR, and DNS zone default in variables.tf.
account_id = "000000000000" # REPLACE with the observability account id

# Cluster access. Prefer IAM Identity Center permission-set role ARNs over IAM
# users (ADR-6). Examples:
#   "arn:aws:iam::000000000000:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_PlatformAdmin_xxxx"
access_platform_admin = []
access_engineer       = []
access_viewer         = []
