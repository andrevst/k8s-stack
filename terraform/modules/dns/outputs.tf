output "zone_id" {
  description = "Private hosted zone id (feed to ExternalDNS and the cert-manager ClusterIssuer)"
  value       = aws_route53_zone.internal.zone_id
}

output "zone_name" {
  description = "Private hosted zone name"
  value       = aws_route53_zone.internal.name
}

output "external_dns_role_arn" {
  description = "IRSA role for ExternalDNS, scoped to the platform zone"
  value       = aws_iam_role.dns_controller["external_dns"].arn
}

output "cert_manager_role_arn" {
  description = "IRSA role for cert-manager DNS-01 challenges, scoped to the platform zone"
  value       = aws_iam_role.dns_controller["cert_manager"].arn
}
