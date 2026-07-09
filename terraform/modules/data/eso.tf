# IRSA role for External Secrets Operator (ARCHITECTURE 8.6). Scoped to the
# RDS-managed Grafana credential and an obs/ prefix for platform secrets
# (Slack/PagerDuty tokens, OIDC client secrets) - ESO cannot read anything
# else in Secrets Manager.

data "aws_iam_policy_document" "eso_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:sub"
      values   = ["system:serviceaccount:external-secrets:external-secrets"]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "eso_access" {
  statement {
    effect = "Allow"
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret",
      "secretsmanager:ListSecretVersionIds",
    ]
    resources = concat(
      var.enable_grafana_db ? [aws_rds_cluster.grafana[0].master_user_secret[0].secret_arn] : [],
      ["arn:aws:secretsmanager:*:*:secret:obs/*"],
    )
  }
}

resource "aws_iam_role" "eso" {
  name               = "${var.cluster_name}-external-secrets"
  assume_role_policy = data.aws_iam_policy_document.eso_assume.json
  tags               = merge(local.base_tags, { Component = "external-secrets" })
}

resource "aws_iam_role_policy" "eso" {
  name   = "secrets-manager-read"
  role   = aws_iam_role.eso.id
  policy = data.aws_iam_policy_document.eso_access.json
}
