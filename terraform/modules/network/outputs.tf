output "vpc_id" {
  description = "Observability VPC id"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "VPC CIDR block"
  value       = aws_vpc.main.cidr_block
}

output "private_subnet_ids" {
  description = "Private subnet ids (multi-AZ) for the cluster, nodes, and data stores"
  value       = aws_subnet.private[*].id
}

output "public_subnet_ids" {
  description = "Public subnet ids (NAT gateways only)"
  value       = aws_subnet.public[*].id
}

output "private_route_table_ids" {
  description = "Private route table ids (for additional gateway endpoints or TGW routes)"
  value       = aws_route_table.private[*].id
}
