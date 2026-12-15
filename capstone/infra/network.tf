# Same shape as the Week 5 VPC, now in code: 2 public subnets (ALB, NAT),
# 2 private app subnets (Fargate tasks, bastion) and 2 isolated database
# subnets (RDS; no route to the internet at all).
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "5.8.1"

  name = "${var.name}-vpc"
  cidr = "10.20.0.0/16"
  azs  = var.azs

  public_subnets   = ["10.20.1.0/24", "10.20.2.0/24"]
  private_subnets  = ["10.20.11.0/24", "10.20.12.0/24"]
  database_subnets = ["10.20.21.0/24", "10.20.22.0/24"]

  create_database_subnet_group           = true
  database_subnet_group_name             = "${var.name}-db"
  create_database_subnet_route_table     = true
  create_database_internet_gateway_route = false
  create_database_nat_gateway_route      = false

  # One NAT in AZ a: cheapest option that still lets private tasks pull from ECR.
  # It is a single point of failure for egress (see docs/dr-runbook.md).
  enable_nat_gateway     = true
  single_nat_gateway     = true
  one_nat_gateway_per_az = false

  enable_dns_hostnames = true
  enable_dns_support   = true

  public_subnet_tags   = { Tier = "public" }
  private_subnet_tags  = { Tier = "private-app" }
  database_subnet_tags = { Tier = "private-db" }
}
