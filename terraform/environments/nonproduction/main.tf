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

# Bootstrap order (ARCHITECTURE ADR-8): terraform creates the network, the
# cluster, the data layer, DNS, and access, plus the Karpenter/IRSA plumbing.
# ArgoCD (installed as the one Helm bootstrap) then reconciles the LGTM stack
# and all add-ons from Git (see ../../../gitops). Module seams:
#   network - VPC, subnets, NAT, VPC endpoints (no compute)
#   eks     - control plane, core add-ons, bootstrap nodes, Karpenter plumbing
#   data    - S3 telemetry buckets, per-component IRSA, Grafana Aurora
#   dns     - private hosted zone + ExternalDNS/cert-manager IRSA
#   access  - tiered EKS Access Entries

module "network" {
  source       = "../../modules/network"
  cluster_name = var.cluster_name
  environment  = var.environment
  region       = var.region
  vpc_cidr     = var.vpc_cidr

  # One NAT gateway in nonproduction to keep the hourly cost down (FINOPS 2);
  # production runs one per AZ.
  single_nat_gateway = true
}

module "eks" {
  source             = "../../modules/eks"
  cluster_name       = var.cluster_name
  region             = var.region
  account_id         = var.account_id
  environment        = var.environment
  kubernetes_version = var.kubernetes_version
  vpc_id             = module.network.vpc_id
  private_subnet_ids = module.network.private_subnet_ids
  enable_karpenter   = true

  # Private API endpoint; operators reach it over VPN/PrivateLink (ADR-9).
  endpoint_public_access = false
}

module "data" {
  source                    = "../../modules/data"
  cluster_name              = var.cluster_name
  environment               = var.environment
  oidc_provider_arn         = module.eks.oidc_provider_arn
  oidc_provider_url         = module.eks.oidc_provider_url
  vpc_id                    = module.network.vpc_id
  private_subnet_ids        = module.network.private_subnet_ids
  cluster_security_group_id = module.eks.node_security_group_id

  # Shorter retention in nonprod to control cost (FINOPS 5).
  metrics_expiration_days = 90
  logs_expiration_days    = 14
  traces_expiration_days  = 7
}

module "dns" {
  source            = "../../modules/dns"
  cluster_name      = var.cluster_name
  environment       = var.environment
  vpc_id            = module.network.vpc_id
  zone_name         = var.dns_zone_name
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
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
