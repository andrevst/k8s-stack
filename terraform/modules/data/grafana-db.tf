# External Postgres for Grafana (ARCHITECTURE 8.5). Grafana state is data, not
# config: it reads its admin secret only on first init, so its database must
# outlive the cluster and any pod. Aurora Serverless v2 keeps the cost floor
# low (Grafana metadata is small, FINOPS 6) while scaling for dashboard-heavy
# use. The master password is managed by RDS in Secrets Manager - never in Git
# or state - and reaches Grafana via External Secrets (ARCHITECTURE 8.6).

resource "aws_db_subnet_group" "grafana" {
  name       = "${var.cluster_name}-grafana"
  subnet_ids = var.private_subnet_ids
  tags       = merge(local.base_tags, { Component = "grafana" })
}

resource "aws_security_group" "grafana_db" {
  name        = "${var.cluster_name}-grafana-db"
  description = "Postgres from the observability cluster nodes only"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Postgres from cluster nodes"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.cluster_security_group_id]
  }

  tags = merge(local.base_tags, { Component = "grafana" })
}

resource "aws_rds_cluster" "grafana" {
  cluster_identifier          = "${var.cluster_name}-grafana"
  engine                      = "aurora-postgresql"
  engine_mode                 = "provisioned"
  database_name               = "grafana"
  master_username             = "grafana"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.grafana.name
  vpc_security_group_ids      = [aws_security_group.grafana_db.id]
  storage_encrypted           = true
  kms_key_id                  = var.kms_key_arn
  backup_retention_period     = 7
  deletion_protection         = var.grafana_db_deletion_protection

  # Grafana metadata is small; keep the floor low (FINOPS 6).
  serverlessv2_scaling_configuration {
    min_capacity = 0.5
    max_capacity = 4
  }

  tags = merge(local.base_tags, { Component = "grafana" })
}

resource "aws_rds_cluster_instance" "grafana" {
  count               = var.grafana_db_instance_count
  identifier          = "${var.cluster_name}-grafana-${count.index}"
  cluster_identifier  = aws_rds_cluster.grafana.id
  instance_class      = "db.serverless"
  engine              = aws_rds_cluster.grafana.engine
  engine_version      = aws_rds_cluster.grafana.engine_version
  publicly_accessible = false
  tags                = merge(local.base_tags, { Component = "grafana" })
}
