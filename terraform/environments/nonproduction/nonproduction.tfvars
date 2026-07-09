region             = "us-east-1"
account_id         = "000000000000" # REPLACE with the observability account id
environment        = "nonproduction"
cluster_name       = "obs-nonprod"
kubernetes_version = "1.35"

# The network module creates the VPC: private cluster subnets across 3 AZs,
# small public subnets for NAT only, an S3 gateway endpoint, and the interface
# endpoints a private cluster needs. Pick a CIDR that does not collide with
# monitored-account VPCs.
vpc_cidr      = "10.64.0.0/16"
dns_zone_name = "nonprod.obs.internal"

# Cluster access. Prefer IAM Identity Center permission-set role ARNs over IAM
# users (ADR-6). Examples:
#   "arn:aws:iam::000000000000:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_PlatformAdmin_xxxx"
access_platform_admin = []
access_engineer       = []
access_viewer         = []
