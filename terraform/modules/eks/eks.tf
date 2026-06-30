locals {
  cluster_full_name = "${var.cluster_name}-cluster"
  base_tags = merge(var.tags, {
    Environment = var.environment
    Project     = "observability-platform"
    ManagedBy   = "terraform"
  })
}

# ---------------------------------------------------------------------------
# Control plane
# ---------------------------------------------------------------------------
# Learning applied: the prior platform runs API_AND_CONFIG_MAP because its
# clusters predate Access Entries and still carry an aws-auth ConfigMap. This
# is a greenfield cluster, so it starts in API mode directly (ADR-6). No
# aws-auth ConfigMap is created; all human access goes through Access Entries
# (see the k8s-access module) mapped to IAM Identity Center.
#
# bootstrap_cluster_creator_admin_permissions is set false so the creating
# principal does not silently become cluster admin; admin is granted
# explicitly via an Access Entry. This is the opposite of the prior platform,
# which kept it true to match an already-bootstrapped cluster.
resource "aws_eks_cluster" "main" {
  name     = local.cluster_full_name
  role_arn = aws_iam_role.cluster.arn
  version  = var.kubernetes_version

  vpc_config {
    subnet_ids              = var.private_subnet_ids
    endpoint_private_access = true
    endpoint_public_access  = var.endpoint_public_access
    public_access_cidrs     = var.endpoint_public_access ? var.public_access_cidrs : null
  }

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = false
  }

  # Control plane logging on from day one; cheap relative to the value during
  # an incident.
  enabled_cluster_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  tags = local.base_tags
}

data "aws_eks_cluster_auth" "main" {
  name = aws_eks_cluster.main.name
}

# ---------------------------------------------------------------------------
# Core add-ons managed by EKS (kept off the GitOps path on purpose: these must
# exist before ArgoCD and the CNI before any pod schedules).
# ---------------------------------------------------------------------------
resource "aws_eks_addon" "vpc_cni" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "vpc-cni"
  resolve_conflicts_on_update = "OVERWRITE"
  tags                        = local.base_tags
}

resource "aws_eks_addon" "coredns" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "coredns"
  resolve_conflicts_on_update = "OVERWRITE"
  depends_on                  = [aws_eks_node_group.bootstrap]
  tags                        = local.base_tags
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "kube-proxy"
  resolve_conflicts_on_update = "OVERWRITE"
  tags                        = local.base_tags
}

# EBS CSI is needed for the LGTM components that use PVCs (ingester WAL,
# compactor scratch). IRSA role wired in iam.tf.
resource "aws_eks_addon" "ebs_csi" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "aws-ebs-csi-driver"
  service_account_role_arn    = aws_iam_role.ebs_csi.arn
  resolve_conflicts_on_update = "OVERWRITE"
  tags                        = local.base_tags
}

# ---------------------------------------------------------------------------
# Bootstrap node group (On-Demand, small). Karpenter provisions everything
# else. ignore_changes on scaling mirrors the prior platform so out-of-band
# scaling does not fight terraform.
# ---------------------------------------------------------------------------
resource "aws_eks_node_group" "bootstrap" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${var.cluster_name}-bootstrap"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = var.private_subnet_ids

  scaling_config {
    desired_size = var.bootstrap_node_desired_size
    max_size     = var.bootstrap_node_max_size
    min_size     = var.bootstrap_node_min_size
  }

  instance_types = var.bootstrap_instance_types
  capacity_type  = "ON_DEMAND"
  disk_size      = 50

  labels = {
    "observability.platform/pool" = "bootstrap"
  }

  lifecycle {
    create_before_destroy = true
    ignore_changes = [
      scaling_config[0].desired_size,
    ]
  }

  tags = merge(local.base_tags, { Pool = "bootstrap" })
}
