# Network for the single-purpose observability cluster (ARCHITECTURE 7.1).
# Private cluster: nodes, control plane ENIs, and the internal ALB/NLB all live
# in private subnets. Public subnets exist only to host NAT gateways for
# outbound egress (image pulls, AWS APIs not covered by endpoints). Telemetry
# ingest arrives over PrivateLink (ADR-9), never the internet.

locals {
  cluster_full_name = "${var.cluster_name}-cluster"
  base_tags = merge(var.tags, {
    Environment = var.environment
    Project     = "observability-platform"
    ManagedBy   = "terraform"
  })

  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  # /16 VPC carved as: private /20 per AZ (nodes and pods need the space),
  # public /24 per AZ (NAT only).
  private_cidrs = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 4, i)]
  public_cidrs  = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 8, 240 + i)]

  nat_gateway_count = var.single_nat_gateway ? 1 : var.az_count
}

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(local.base_tags, { Name = "${var.cluster_name}-vpc" })
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = merge(local.base_tags, { Name = "${var.cluster_name}-igw" })
}

# ---------------------------------------------------------------------------
# Subnets. Tags matter: the AWS LB Controller discovers subnets by role tag,
# and Karpenter discovers subnets by karpenter.sh/discovery (must match the
# EC2NodeClass selector in gitops/manifests/karpenter).
# ---------------------------------------------------------------------------
resource "aws_subnet" "private" {
  count             = var.az_count
  vpc_id            = aws_vpc.main.id
  cidr_block        = local.private_cidrs[count.index]
  availability_zone = local.azs[count.index]
  tags = merge(local.base_tags, {
    Name                              = "${var.cluster_name}-private-${local.azs[count.index]}"
    "kubernetes.io/role/internal-elb" = "1"
    "karpenter.sh/discovery"          = local.cluster_full_name
  })
}

resource "aws_subnet" "public" {
  count             = var.az_count
  vpc_id            = aws_vpc.main.id
  cidr_block        = local.public_cidrs[count.index]
  availability_zone = local.azs[count.index]
  tags = merge(local.base_tags, {
    Name                     = "${var.cluster_name}-public-${local.azs[count.index]}"
    "kubernetes.io/role/elb" = "1"
  })
}

# ---------------------------------------------------------------------------
# NAT. Nonproduction runs a single NAT gateway to save the per-AZ hourly cost;
# production runs one per AZ so an AZ loss does not take down egress for the
# surviving AZs (NFR-2 applies to the platform's own dependencies too).
# ---------------------------------------------------------------------------
resource "aws_eip" "nat" {
  count  = local.nat_gateway_count
  domain = "vpc"
  tags   = merge(local.base_tags, { Name = "${var.cluster_name}-nat-${count.index}" })
}

resource "aws_nat_gateway" "main" {
  count         = local.nat_gateway_count
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id
  tags          = merge(local.base_tags, { Name = "${var.cluster_name}-nat-${local.azs[count.index]}" })
  depends_on    = [aws_internet_gateway.main]
}

# ---------------------------------------------------------------------------
# Routing.
# ---------------------------------------------------------------------------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags   = merge(local.base_tags, { Name = "${var.cluster_name}-public" })
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  count          = var.az_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# One route table per private subnet so each AZ can point at its own NAT when
# NAT-per-AZ is enabled.
resource "aws_route_table" "private" {
  count  = var.az_count
  vpc_id = aws_vpc.main.id
  tags   = merge(local.base_tags, { Name = "${var.cluster_name}-private-${local.azs[count.index]}" })
}

resource "aws_route" "private_nat" {
  count                  = var.az_count
  route_table_id         = aws_route_table.private[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main[var.single_nat_gateway ? 0 : count.index].id
}

resource "aws_route_table_association" "private" {
  count          = var.az_count
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}
