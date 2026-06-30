# Per-component IRSA roles. Each LGTM backend gets its own role scoped to its
# own bucket(s), so a compromised Loki cannot read Tempo data. No static keys
# (ARCHITECTURE 8.2). Mimir gets both its blocks and ruler bucket.

locals {
  component_buckets = {
    mimir = [aws_s3_bucket.telemetry["mimir_blocks"].arn, aws_s3_bucket.telemetry["mimir_ruler"].arn]
    loki  = [aws_s3_bucket.telemetry["loki_chunks"].arn]
    tempo = [aws_s3_bucket.telemetry["tempo_traces"].arn]
  }
}

data "aws_iam_policy_document" "assume" {
  for_each = local.component_buckets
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
      values   = ["system:serviceaccount:${var.namespaces[each.key]}:${var.service_accounts[each.key]}"]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "bucket_access" {
  for_each = local.component_buckets
  statement {
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = each.value
  }
  statement {
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for arn in each.value : "${arn}/*"]
  }
}

resource "aws_iam_role" "component" {
  for_each           = local.component_buckets
  name               = "${var.cluster_name}-${each.key}-s3"
  assume_role_policy = data.aws_iam_policy_document.assume[each.key].json
  tags               = merge(local.base_tags, { Component = each.key })
}

resource "aws_iam_role_policy" "component" {
  for_each = local.component_buckets
  name     = "${each.key}-s3-access"
  role     = aws_iam_role.component[each.key].id
  policy   = data.aws_iam_policy_document.bucket_access[each.key].json
}
