output "bucket_names" {
  description = "Map of signal to S3 bucket name (feed into Helm values for each backend)"
  value       = { for k, b in aws_s3_bucket.telemetry : k => b.id }
}

output "component_role_arns" {
  description = "Map of component to IRSA role ARN. Annotate each backend service account with eks.amazonaws.com/role-arn."
  value       = { for k, r in aws_iam_role.component : k => r.arn }
}
