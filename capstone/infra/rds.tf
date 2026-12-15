locals {
  restoring = var.db_snapshot_identifier != null
}

# Same idea for the exported RDS error log: create it first so destroy removes it.
resource "aws_cloudwatch_log_group" "rds_error" {
  name              = "/aws/rds/instance/${var.name}-db/error"
  retention_in_days = var.log_retention_days
}

resource "aws_db_instance" "main" {
  identifier     = "${var.name}-db"
  engine         = "mysql"
  engine_version = "8.4" # 8.0 is in paid Extended Support; 8.4 = latest minor of the 8.4 LTS line
  instance_class = var.db_instance_class

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  # A fresh DB gets an empty training_data schema; a restore brings its own.
  db_name             = local.restoring ? null : "training_data"
  username            = local.restoring ? null : "admin"
  snapshot_identifier = var.db_snapshot_identifier

  # RDS generates the master password and stores it in Secrets Manager.
  # Terraform never sees it, so it is not in variables or state.
  manage_master_user_password = true

  db_subnet_group_name   = module.vpc.database_subnet_group_name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  multi_az               = var.db_multi_az
  availability_zone      = var.db_multi_az ? null : var.azs[0]

  backup_retention_period  = var.db_backup_retention_days # >0 turns on PITR
  backup_window            = "08:00-08:30"                # ~midnight Pacific
  maintenance_window       = "sun:09:00-sun:09:30"
  copy_tags_to_snapshot    = true
  delete_automated_backups = true # don't leave billable retained backups behind (Week 4 lesson)

  skip_final_snapshot       = var.db_skip_final_snapshot
  final_snapshot_identifier = var.db_skip_final_snapshot ? null : "${var.name}-final-${formatdate("YYYYMMDDhhmm", timestamp())}"
  deletion_protection       = false

  auto_minor_version_upgrade      = true
  apply_immediately               = true
  enabled_cloudwatch_logs_exports = ["error"]

  lifecycle {
    ignore_changes = [final_snapshot_identifier, snapshot_identifier]
  }

  depends_on = [aws_cloudwatch_log_group.rds_error]
}
