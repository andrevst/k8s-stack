# Karpenter infrastructure (IAM + Spot interruption handling). Mirrors the
# prior platform's working pattern: an SQS interruption queue fed by
# EventBridge, a controller IRSA role, and a node instance profile. The
# Karpenter controller and its NodePools/EC2NodeClasses are deployed via
# ArgoCD, not here (ADR-5, ADR-8). This module only creates the AWS-side
# plumbing the controller needs.
#
# This is the self-managed Karpenter path (ADR-11). EKS Auto Mode would let AWS
# own this plumbing and the node IAM, removing most of this file and the
# bootstrap node group, in exchange for a ~12% per-instance fee; revisit at
# steady state per ADR-11.

locals {
  karpenter_key       = "primary"
  karpenter_singleton = var.enable_karpenter ? { (local.karpenter_key) = true } : {}
}

# The EC2NodeClass discovers the cluster security group by this tag (the
# network module tags the private subnets the same way). EKS creates the SG,
# so the tag has to be added after the fact.
resource "aws_ec2_tag" "cluster_sg_karpenter_discovery" {
  for_each    = local.karpenter_singleton
  resource_id = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  key         = "karpenter.sh/discovery"
  value       = local.cluster_full_name
}

resource "aws_sqs_queue" "karpenter_interruption" {
  for_each                  = local.karpenter_singleton
  name                      = "${var.cluster_name}-karpenter-interruption"
  message_retention_seconds = 300
  sqs_managed_sse_enabled   = true
  tags                      = merge(local.base_tags, { Project = "karpenter" })
}

resource "aws_sqs_queue_policy" "karpenter_interruption" {
  for_each  = local.karpenter_singleton
  queue_url = aws_sqs_queue.karpenter_interruption[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = ["events.amazonaws.com", "sqs.amazonaws.com"] }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.karpenter_interruption[each.key].arn
    }]
  })
}

# One EventBridge rule per interruption/health event class, all targeting the
# same queue.
resource "aws_cloudwatch_event_rule" "karpenter" {
  for_each = var.enable_karpenter ? {
    spot_interruption = ["aws.ec2"]
    rebalance         = ["aws.ec2"]
    state_change      = ["aws.ec2"]
    health            = ["aws.health"]
  } : {}
  name = "${var.cluster_name}-karpenter-${each.key}"
  event_pattern = jsonencode({
    "spot_interruption" = { source = ["aws.ec2"], detail-type = ["EC2 Spot Instance Interruption Warning"] }
    "rebalance"         = { source = ["aws.ec2"], detail-type = ["EC2 Instance Rebalance Recommendation"] }
    "state_change"      = { source = ["aws.ec2"], detail-type = ["EC2 Instance State-change Notification"] }
    "health"            = { source = ["aws.health"], detail-type = ["AWS Health Event"] }
  }[each.key])
  tags = merge(local.base_tags, { Project = "karpenter" })
}

resource "aws_cloudwatch_event_target" "karpenter" {
  for_each  = aws_cloudwatch_event_rule.karpenter
  rule      = each.value.name
  target_id = "KarpenterInterruptionQueue"
  arn       = aws_sqs_queue.karpenter_interruption[local.karpenter_key].arn
}

# ---- controller IRSA role --------------------------------------------------
resource "aws_iam_role" "karpenter_controller" {
  for_each = local.karpenter_singleton
  name     = "${var.cluster_name}-karpenter-controller"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.eks.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${replace(aws_iam_openid_connect_provider.eks.url, "https://", "")}:sub" = "system:serviceaccount:karpenter:karpenter"
          "${replace(aws_iam_openid_connect_provider.eks.url, "https://", "")}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
  tags = merge(local.base_tags, { Project = "karpenter" })
}

resource "aws_iam_policy" "karpenter_controller" {
  for_each = local.karpenter_singleton
  name     = "${var.cluster_name}-karpenter-controller"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ec2:CreateFleet", "ec2:CreateLaunchTemplate", "ec2:CreateLaunchTemplateVersion",
          "ec2:CreateTags", "ec2:DeleteLaunchTemplate", "ec2:RunInstances", "ec2:TerminateInstances",
          "ec2:Describe*", "ec2:GetLaunchTemplateData", "pricing:GetProducts",
          "servicequotas:GetServiceQuota", "servicequotas:ListServiceQuotas"
        ]
        Resource = "*"
      },
      { Effect = "Allow", Action = ["eks:DescribeCluster"], Resource = aws_eks_cluster.main.arn },
      { Effect = "Allow", Action = ["iam:PassRole"], Resource = aws_iam_role.karpenter_node[each.key].arn },
      {
        Effect    = "Allow", Action = ["iam:CreateServiceLinkedRole"], Resource = "*"
        Condition = { StringEquals = { "iam:AWSServiceName" = "spot.amazonaws.com" } }
      },
      { Effect = "Allow", Action = ["iam:ListInstanceProfiles", "iam:ListInstanceProfilesForRole"], Resource = "*" },
      {
        Effect   = "Allow"
        Action   = ["sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl", "sqs:ReceiveMessage"]
        Resource = aws_sqs_queue.karpenter_interruption[each.key].arn
      },
      { Effect = "Allow", Action = ["ssm:GetParameter"], Resource = "arn:aws:ssm:${var.region}::parameter/aws/service/*" }
    ]
  })
  tags = merge(local.base_tags, { Project = "karpenter" })
}

resource "aws_iam_role_policy_attachment" "karpenter_controller" {
  for_each   = local.karpenter_singleton
  role       = aws_iam_role.karpenter_controller[each.key].name
  policy_arn = aws_iam_policy.karpenter_controller[each.key].arn
}

# ---- node instance profile -------------------------------------------------
resource "aws_iam_role" "karpenter_node" {
  for_each = local.karpenter_singleton
  name     = "${var.cluster_name}-karpenter-node"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
  tags = merge(local.base_tags, { Project = "karpenter" })
}

resource "aws_iam_role_policy_attachment" "karpenter_node" {
  for_each = var.enable_karpenter ? toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ]) : toset([])
  role       = aws_iam_role.karpenter_node[local.karpenter_key].name
  policy_arn = each.value
}

resource "aws_iam_instance_profile" "karpenter_node" {
  for_each = local.karpenter_singleton
  name     = "${var.cluster_name}-karpenter-node"
  role     = aws_iam_role.karpenter_node[each.key].name
  tags     = merge(local.base_tags, { Project = "karpenter" })
}
