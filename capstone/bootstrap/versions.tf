terraform {
  required_version = ">= 1.10" # S3-native state locking (use_lockfile) needs 1.10+

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Bootstrap creates the state bucket, so its very first apply ran with local
  # state; then this block was added and `terraform init -migrate-state` moved
  # bootstrap's own state into the bucket it had just created.
  # (Fresh account: comment this out, apply, uncomment, init -migrate-state.)
  backend "s3" {
    bucket       = "propertylite-tfstate-722160255251"
    key          = "bootstrap/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "propertylite-capstone"
      ManagedBy = "terraform"
      Env       = "prod"
      Layer     = "bootstrap"
    }
  }
}

data "aws_caller_identity" "current" {}
