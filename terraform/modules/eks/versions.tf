# Version constraints only. Modules declare requirements; the environment
# roots own the actual provider configurations, so this module can be reused
# (and used with for_each) without inherited provider state. The kubernetes and
# helm providers were removed on purpose: nothing inside the cluster is
# terraform-managed - ArgoCD owns in-cluster workloads (ADR-8), and the one
# Helm bootstrap of ArgoCD itself runs from the CLI (terraform/README.md).
#
# aws 6.x is a breaking release (region/default_tags handling); run a plan and
# read the v6 upgrade guide before applying to pre-6 state.

terraform {
  # 1.11 for GA S3-native state locking (use_lockfile; replaces the DynamoDB
  # lock table). 1.10 also works with use_lockfile if you must stay lower.
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}
