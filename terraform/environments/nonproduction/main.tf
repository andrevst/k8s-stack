provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = "observability-platform"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

# Bootstrap order (ARCHITECTURE ADR-8): terraform creates the cluster, storage,
# and access, plus the Karpenter/IRSA plumbing. ArgoCD (installed as the one
# Helm bootstrap) then reconciles the LGTM stack and all add-ons from Git.

module "eks" {
  source             = "../../modules/eks"
  cluster_name       = var.cluster_name
  region             = var.region
  account_id         = var.account_id
  environment        = var.environment
  kubernetes_version = var.kubernetes_version
  vpc_id             = var.vpc_id
  private_subnet_ids = var.private_subnet_ids
  enable_karpenter   = true

  # Private API endpoint; operators reach it over VPN/PrivateLink (ADR-9).
  endpoint_public_access = false
}

module "storage" {
  source            = "../../modules/observability-storage"
  cluster_name      = var.cluster_name
  environment       = var.environment
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url

  # Shorter retention in nonprod to control cost (FINOPS 5).
  metrics_expiration_days = 90
  logs_expiration_days    = 14
  traces_expiration_days  = 7
}

module "access" {
  source       = "../../modules/k8s-access"
  cluster_name = module.eks.cluster_name
  access = {
    platform_admin = var.access_platform_admin
    engineer       = var.access_engineer
    viewer         = var.access_viewer
  }
}
