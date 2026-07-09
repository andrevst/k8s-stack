output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "vpc_id" {
  value = module.network.vpc_id
}

output "private_subnet_ids" {
  value = module.network.private_subnet_ids
}

output "oidc_provider_arn" {
  value = module.eks.oidc_provider_arn
}

# Feed these into the ArgoCD-managed Helm values (gitops/values/<env>) after
# the first apply.
output "karpenter_controller_role_arn" {
  value = module.eks.karpenter_controller_role_arn
}

output "karpenter_node_instance_profile" {
  value = module.eks.karpenter_node_instance_profile
}

output "karpenter_interruption_queue" {
  value = module.eks.karpenter_interruption_queue
}

output "telemetry_bucket_names" {
  value = module.data.bucket_names
}

output "component_irsa_role_arns" {
  value = module.data.component_role_arns
}

output "lb_controller_role_arn" {
  value = module.eks.lb_controller_role_arn
}

output "external_secrets_role_arn" {
  value = module.data.external_secrets_role_arn
}

output "grafana_db_endpoint" {
  value = module.data.grafana_db_endpoint
}

output "grafana_db_secret_arn" {
  value = module.data.grafana_db_secret_arn
}

output "dns_zone_id" {
  value = module.dns.zone_id
}

output "external_dns_role_arn" {
  value = module.dns.external_dns_role_arn
}

output "cert_manager_role_arn" {
  value = module.dns.cert_manager_role_arn
}
