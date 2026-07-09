# Data layer: everything stateful on the AWS side. One S3 bucket per signal
# plus a ruler/config bucket (ARCHITECTURE 7.3), the per-component IRSA roles
# (irsa.tf), and the external Grafana database (grafana-db.tf). Each bucket is
# private, versioned, encrypted, and lifecycle-managed per the retention tier.
# Loki is the request-heavy tenant of S3; the FinOps layer pairs this with a
# caching tier in-cluster to cut GET volume (FINOPS 6).

locals {
  base_tags = merge(var.tags, {
    Environment = var.environment
    Project     = "observability-platform"
    ManagedBy   = "terraform"
  })

  buckets = {
    mimir_blocks = "${var.cluster_name}-mimir-blocks-${var.environment}"
    mimir_ruler  = "${var.cluster_name}-mimir-ruler-${var.environment}"
    loki_chunks  = "${var.cluster_name}-loki-chunks-${var.environment}"
    tempo_traces = "${var.cluster_name}-tempo-traces-${var.environment}"
  }
}

resource "aws_s3_bucket" "telemetry" {
  for_each = local.buckets
  bucket   = each.value
  tags     = merge(local.base_tags, { Signal = each.key })
}

resource "aws_s3_bucket_public_access_block" "telemetry" {
  for_each                = aws_s3_bucket.telemetry
  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "telemetry" {
  for_each = aws_s3_bucket.telemetry
  bucket   = each.value.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "telemetry" {
  for_each = aws_s3_bucket.telemetry
  bucket   = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = var.kms_key_arn == null ? "AES256" : "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = var.kms_key_arn != null
  }
}

# Lifecycle: clean up incomplete multipart uploads everywhere (a quiet cost),
# then per-signal transition/expiry.
resource "aws_s3_bucket_lifecycle_configuration" "telemetry" {
  for_each = aws_s3_bucket.telemetry
  bucket   = each.value.id

  rule {
    id     = "abort-incomplete-multipart"
    status = "Enabled"
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  dynamic "rule" {
    for_each = each.key == "mimir_blocks" ? [1] : []
    content {
      id     = "metrics-tiering"
      status = "Enabled"
      transition {
        days          = var.metrics_ia_transition_days
        storage_class = "STANDARD_IA"
      }
      expiration {
        days = var.metrics_expiration_days
      }
    }
  }

  dynamic "rule" {
    for_each = each.key == "loki_chunks" ? [1] : []
    content {
      id     = "logs-expiry"
      status = "Enabled"
      expiration {
        days = var.logs_expiration_days
      }
    }
  }

  dynamic "rule" {
    for_each = each.key == "tempo_traces" ? [1] : []
    content {
      id     = "traces-expiry"
      status = "Enabled"
      expiration {
        days = var.traces_expiration_days
      }
    }
  }
}
