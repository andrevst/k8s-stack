output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "oidc_provider_arn" {
  value = module.eks.oidc_provider_arn
}

# Feed these into the ArgoCD-managed Helm values for Karpenter and the LGTM
# backends after the first apply.
output "karpenter_controller_role_arn" {
  value = module.eks.karpenter_controller_role_arn
}

output "karpenter_node_instance_profile" {
  value = module.eks.karpenter_node_instance_profile
}

output "telemetry_bucket_names" {
  value = module.storage.bucket_names
}

output "component_irsa_role_arns" {
  value = module.storage.component_role_arns
}
