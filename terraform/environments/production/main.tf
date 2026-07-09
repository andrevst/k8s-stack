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

# Same module composition as nonproduction (see that main.tf for the seams).
# Production differences: NAT per AZ, full retention defaults, two Aurora
# instances for Grafana, and deletion protection on stateful stores.

module "network" {
  source       = "../../modules/network"
  cluster_name = var.cluster_name
  environment  = var.environment
  region       = var.region
  vpc_cidr     = var.vpc_cidr

  # One NAT per AZ so an AZ loss does not take down egress (NFR-2).
  single_nat_gateway = false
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

  endpoint_public_access = false

  # Production bootstrap pool is slightly larger so ArgoCD, Karpenter, and
  # CoreDNS survive a node loss before Karpenter capacity exists.
  bootstrap_node_min_size     = 3
  bootstrap_node_desired_size = 3
  bootstrap_node_max_size     = 5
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

  # Retention follows the module defaults (ARCHITECTURE 7.3): metrics ~13
  # months with IA tiering, logs 30 days, traces 14 days. Per-tenant overrides
  # happen in the LGTM config, not here.
  grafana_db_instance_count      = 2
  grafana_db_deletion_protection = true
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
