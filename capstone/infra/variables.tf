variable "region" {
  type    = string
  default = "us-east-1"
}

variable "azs" {
  type    = list(string)
  default = ["us-east-1a", "us-east-1b"]
}

variable "name" {
  description = "Prefix for resource names"
  type        = string
  default     = "propertylite"
}

variable "ecr_repo_name" {
  description = "ECR repo created by bootstrap/"
  type        = string
  default     = "property-api"
}

variable "image_tag" {
  description = "Image tag Terraform uses when it first creates the services. After that the pipeline owns the running image."
  type        = string
  default     = "latest"
}

variable "live_desired_count" {
  description = "Tasks in the color that serves :80 at create time (blue)"
  type        = number
  default     = 2
}

variable "standby_desired_count" {
  description = "Tasks in the idle color (warm standby for instant rollback)"
  type        = number
  default     = 1
}

variable "test_listener_cidrs" {
  description = "Who can reach the :8080 pre-cutover test listener. GitHub-hosted runners have no fixed IPs, so it is open by default (see well-architected-review.md)."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "alert_email" {
  description = "SNS email for CloudWatch alarms. Set in terraform.tfvars (gitignored)."
  type        = string
}

# ---------------------------------------------------------------- database ---

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_multi_az" {
  description = "Standby replica in the second AZ. Off to save cost; see dr-runbook.md."
  type        = bool
  default     = false
}

variable "db_snapshot_identifier" {
  description = "If set, the DB is restored from this snapshot instead of starting empty (skips the ~10 min data import on rebuilds)."
  type        = string
  default     = null
}

variable "db_skip_final_snapshot" {
  type    = bool
  default = true
}

variable "db_backup_retention_days" {
  description = "Automated backups + point-in-time restore. 1 day is enough for an environment destroyed every session; use 7-14 in a real account."
  type        = number
  default     = 1
}

# ------------------------------------------------------------------ extras ---

variable "enable_bastion" {
  description = "SSM-only EC2 used to load data and run DB drills. Leave false unless needed."
  type        = bool
  default     = false
}

variable "data_bucket" {
  description = "Private bucket the sanitized dump is staged in during the one-time load"
  type        = string
  default     = "my-training-bucket-abhishaisd"
}

variable "log_retention_days" {
  type    = number
  default = 7
}
