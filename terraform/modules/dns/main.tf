# Private DNS for the platform (ARCHITECTURE 7.1, 8.3). One private hosted
# zone (obs.internal by default) that ExternalDNS writes records into and
# cert-manager uses for DNS-01 challenges on internal certificates. Both
# controllers get their own IRSA role scoped to this one zone, so neither can
# touch any other zone in the account.

locals {
  base_tags = merge(var.tags, {
    Environment = var.environment
    Project     = "observability-platform"
    ManagedBy   = "terraform"
  })

  # Both controllers need the same two permission shapes: change records in
  # this zone, list zones to find it.
  dns_controllers = {
    external_dns = {
      namespace       = var.namespaces["external_dns"]
      service_account = var.service_accounts["external_dns"]
    }
    cert_manager = {
      namespace       = var.namespaces["cert_manager"]
      service_account = var.service_accounts["cert_manager"]
    }
  }
}

resource "aws_route53_zone" "internal" {
  name = var.zone_name

  vpc {
    vpc_id = var.vpc_id
  }

  tags = merge(local.base_tags, { Name = var.zone_name })
}

data "aws_iam_policy_document" "assume" {
  for_each = local.dns_controllers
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
      values   = ["system:serviceaccount:${each.value.namespace}:${each.value.service_account}"]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "zone_access" {
  statement {
    effect    = "Allow"
    actions   = ["route53:ChangeResourceRecordSets", "route53:ListResourceRecordSets"]
    resources = [aws_route53_zone.internal.arn]
  }
  statement {
    effect    = "Allow"
    actions   = ["route53:ListHostedZones", "route53:ListHostedZonesByName", "route53:GetChange"]
    resources = ["*"]
  }
}

resource "aws_iam_role" "dns_controller" {
  for_each           = local.dns_controllers
  name               = "${var.cluster_name}-${replace(each.key, "_", "-")}-route53"
  assume_role_policy = data.aws_iam_policy_document.assume[each.key].json
  tags               = merge(local.base_tags, { Component = replace(each.key, "_", "-") })
}

resource "aws_iam_role_policy" "dns_controller" {
  for_each = local.dns_controllers
  name     = "route53-zone-access"
  role     = aws_iam_role.dns_controller[each.key].id
  policy   = data.aws_iam_policy_document.zone_access.json
}
