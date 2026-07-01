region             = "us-east-1"
account_id         = "000000000000" # REPLACE with the observability account id
environment        = "nonproduction"
cluster_name       = "obs-nonprod"
kubernetes_version = "1.35"

# Existing private VPC for the observability cluster. REPLACE with real ids.
# This is a private cluster: no public subnets are required for the cluster
# itself. Internet egress (image pulls) goes through a NAT gateway in the VPC.
vpc_id = "vpc-REPLACE"
private_subnet_ids = [
  "subnet-REPLACE-az-a",
  "subnet-REPLACE-az-b",
  "subnet-REPLACE-az-c",
]

# Cluster access. Prefer IAM Identity Center permission-set role ARNs over IAM
# users (ADR-6). Examples:
#   "arn:aws:iam::000000000000:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_PlatformAdmin_xxxx"
access_platform_admin = []
access_engineer       = []
access_viewer         = []
