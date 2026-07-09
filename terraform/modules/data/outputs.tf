output "bucket_names" {
  description = "Map of signal to S3 bucket name (feed into Helm values for each backend)"
  value       = { for k, b in aws_s3_bucket.telemetry : k => b.id }
}

output "component_role_arns" {
  description = "Map of component to IRSA role ARN. Annotate each backend service account with eks.amazonaws.com/role-arn."
  value       = { for k, r in aws_iam_role.component : k => r.arn }
}

output "grafana_db_endpoint" {
  description = "Writer endpoint of the Grafana Aurora cluster"
  value       = var.enable_grafana_db ? aws_rds_cluster.grafana[0].endpoint : null
}

output "external_secrets_role_arn" {
  description = "IRSA role for External Secrets Operator, scoped to the Grafana credential and the obs/ secret prefix"
  value       = aws_iam_role.eso.arn
}

output "grafana_db_secret_arn" {
  description = "Secrets Manager ARN of the RDS-managed master credential (sync into the cluster via External Secrets)"
  value       = var.enable_grafana_db ? aws_rds_cluster.grafana[0].master_user_secret[0].secret_arn : null
}
