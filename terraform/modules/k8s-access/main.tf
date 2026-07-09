# EKS Access Entries, tiered. Same shape as the prior platform's k8s-access
# module (one entry per principal per tier, stable keys for clean diffs), but
# principals are full ARNs so IAM Identity Center roles work directly.
#
# Tier to policy mapping:
#   platform_admin -> AmazonEKSClusterAdminPolicy (cluster scope)
#   engineer       -> AmazonEKSEditPolicy (namespace-scoped edit)
#   viewer         -> AmazonEKSViewPolicy (read-only)
# AWS-managed access policies are used instead of hand-rolled ClusterRoles so
# the access model is maintained by AWS. Swap to kubernetes_groups + custom
# ClusterRoles if finer control is needed later.

locals {
  admin    = { for arn in var.access.platform_admin : arn => arn }
  engineer = { for arn in var.access.engineer : arn => arn }
  viewer   = { for arn in var.access.viewer : arn => arn }
}

# ---- platform_admin --------------------------------------------------------
resource "aws_eks_access_entry" "admin" {
  for_each      = local.admin
  cluster_name  = var.cluster_name
  principal_arn = each.value
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admin" {
  for_each      = local.admin
  cluster_name  = var.cluster_name
  principal_arn = each.value
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
  access_scope {
    type = "cluster"
  }
  depends_on = [aws_eks_access_entry.admin]
}

# ---- engineer --------------------------------------------------------------
resource "aws_eks_access_entry" "engineer" {
  for_each      = local.engineer
  cluster_name  = var.cluster_name
  principal_arn = each.value
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "engineer" {
  for_each      = local.engineer
  cluster_name  = var.cluster_name
  principal_arn = each.value
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"
  access_scope {
    type = "cluster"
  }
  depends_on = [aws_eks_access_entry.engineer]
}

# ---- viewer ----------------------------------------------------------------
resource "aws_eks_access_entry" "viewer" {
  for_each      = local.viewer
  cluster_name  = var.cluster_name
  principal_arn = each.value
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "viewer" {
  for_each      = local.viewer
  cluster_name  = var.cluster_name
  principal_arn = each.value
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"
  access_scope {
    type = "cluster"
  }
  depends_on = [aws_eks_access_entry.viewer]
}
