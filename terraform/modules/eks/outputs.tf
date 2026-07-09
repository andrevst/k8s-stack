output "cluster_name" {
  description = "Full EKS cluster name"
  value       = aws_eks_cluster.main.name
}

output "cluster_endpoint" {
  description = "EKS API server endpoint"
  value       = aws_eks_cluster.main.endpoint
}

output "cluster_certificate_authority_data" {
  description = "Base64 CA data for the cluster"
  value       = aws_eks_cluster.main.certificate_authority[0].data
}

output "oidc_provider_arn" {
  description = "IAM OIDC provider ARN for IRSA"
  value       = aws_iam_openid_connect_provider.eks.arn
}

output "oidc_provider_url" {
  description = "IAM OIDC provider URL (no scheme) for IRSA trust conditions"
  value       = replace(aws_iam_openid_connect_provider.eks.url, "https://", "")
}

output "karpenter_controller_role_arn" {
  description = "Karpenter controller IRSA role ARN (feed to the Karpenter Helm values via ArgoCD)"
  value       = try(aws_iam_role.karpenter_controller[local.karpenter_key].arn, null)
}

output "karpenter_node_instance_profile" {
  description = "Karpenter node instance profile name (feed to the EC2NodeClass)"
  value       = try(aws_iam_instance_profile.karpenter_node[local.karpenter_key].name, null)
}

output "karpenter_interruption_queue" {
  description = "Karpenter interruption SQS queue name"
  value       = try(aws_sqs_queue.karpenter_interruption[local.karpenter_key].name, null)
}

output "node_security_group_id" {
  description = "Cluster security group id (tag nodes with karpenter.sh/discovery to match)"
  value       = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
}

output "lb_controller_role_arn" {
  description = "IRSA role for the AWS Load Balancer Controller (feed to its Helm values via ArgoCD)"
  value       = aws_iam_role.lb_controller.arn
}
