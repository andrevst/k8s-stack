# Provider versions pinned to current major lines (validated June 2026). The
# kubernetes/helm providers are wired to the cluster that this module creates so
# add-on bootstrap can run in the same apply if desired. Prefer letting ArgoCD
# own in-cluster workloads (see ARCHITECTURE ADR-8); keep helm here only for the
# bootstrap of ArgoCD itself.
#
# Upgrade notes (from the 5.x/2.x baseline of the prior platform):
#   - aws  6.x: breaking release (region/default_tags handling). Run a plan and
#     read the v6 upgrade guide before applying to existing state.
#   - helm 3.x: provider migrated to the plugin framework; the `kubernetes`
#     block is now a nested-object attribute (`kubernetes = { ... }`), and
#     `registry` blocks became a `registries` list. Reflected below.

terraform {
  # 1.11 for GA S3-native state locking (use_lockfile; replaces the DynamoDB
  # lock table). 1.10 also works with use_lockfile if you must stay lower.
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.38"
    }
  }
}

provider "kubernetes" {
  host                   = aws_eks_cluster.main.endpoint
  cluster_ca_certificate = base64decode(aws_eks_cluster.main.certificate_authority[0].data)
  token                  = data.aws_eks_cluster_auth.main.token
}

provider "helm" {
  # helm provider v3: kubernetes is a nested-object attribute, not a block.
  kubernetes = {
    host                   = aws_eks_cluster.main.endpoint
    cluster_ca_certificate = base64decode(aws_eks_cluster.main.certificate_authority[0].data)
    token                  = data.aws_eks_cluster_auth.main.token
  }
}
