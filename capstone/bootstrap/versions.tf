terraform {
  required_version = ">= 1.10" # S3-native state locking (use_lockfile) needs 1.10+

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Bootstrap creates the state bucket, so its first apply runs with local state.
  # After that first apply, uncomment this block and run
  #   terraform init -migrate-state
  # to move bootstrap's own state into the bucket it just created.
  # backend "s3" {
  #   bucket       = "propertylite-tfstate-722160255251"
  #   key          = "bootstrap/terraform.tfstate"
  #   region       = "us-east-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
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
