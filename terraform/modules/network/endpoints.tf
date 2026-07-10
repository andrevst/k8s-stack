# VPC endpoints. The S3 gateway endpoint is free and keeps the LGTM object
# traffic (the platform's biggest data mover) off the NAT path entirely -
# FinOps rank-2/3 drivers go over the AWS backbone instead of metered NAT
# (FINOPS 2). Interface endpoints cost per-hour per-AZ; the list covers what a
# private cluster needs to pull images and run Karpenter without leaving the
# VPC.

locals {
  interface_endpoints = ["ecr.api", "ecr.dkr", "sts", "ec2", "eks", "sqs", "elasticloadbalancing"]
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private[*].id
  tags              = { Name = "${var.cluster_name}-s3" }
}

resource "aws_security_group" "vpc_endpoints" {
  name        = "${var.cluster_name}-vpc-endpoints"
  description = "HTTPS from the VPC to interface endpoints"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTPS from the VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = { Name = "${var.cluster_name}-vpc-endpoints" }
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = toset(local.interface_endpoints)
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
  tags                = { Name = "${var.cluster_name}-${each.value}" }
}
