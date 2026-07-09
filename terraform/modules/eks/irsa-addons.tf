# IRSA role for the AWS Load Balancer Controller (ADR-3): it provisions the
# internal ALB for Grafana/Headlamp and the private NLB for OTLP ingest from
# Ingress/Service resources, so it needs EC2/ELB APIs. The policy below is
# vendored from kubernetes-sigs/aws-load-balancer-controller
# (docs/install/iam_policy.json); refresh it when bumping the controller chart
# version in gitops/apps.

data "aws_iam_policy_document" "lb_controller_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${replace(aws_iam_openid_connect_provider.eks.url, "https://", "")}:sub"
      values   = ["system:serviceaccount:kube-system:aws-load-balancer-controller"]
    }
    condition {
      test     = "StringEquals"
      variable = "${replace(aws_iam_openid_connect_provider.eks.url, "https://", "")}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lb_controller" {
  name               = "${var.cluster_name}-lb-controller"
  assume_role_policy = data.aws_iam_policy_document.lb_controller_assume.json
  tags               = merge(local.base_tags, { Component = "aws-load-balancer-controller" })
}

resource "aws_iam_policy" "lb_controller" {
  name   = "${var.cluster_name}-lb-controller"
  policy = file("${path.module}/policies/aws-load-balancer-controller.json")
  tags   = merge(local.base_tags, { Component = "aws-load-balancer-controller" })
}

resource "aws_iam_role_policy_attachment" "lb_controller" {
  role       = aws_iam_role.lb_controller.name
  policy_arn = aws_iam_policy.lb_controller.arn
}
