terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

# ---------------------------------------------------------------------------
# Network: same VPC module as week-08. NAT is off because the task runs in a
# public subnet with a public IP, so it doesn't need a NAT to reach ECR.
# (The capstone turns NAT back on when the tasks move behind an ALB.)
# ---------------------------------------------------------------------------
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "5.8.1"

  name = "training-vpc-tf"
  cidr = "10.1.0.0/16"

  azs             = ["us-east-1a", "us-east-1b"]
  public_subnets  = ["10.1.1.0/24", "10.1.2.0/24"]
  private_subnets = ["10.1.101.0/24", "10.1.102.0/24"]

  enable_nat_gateway = false

  tags = {
    Project   = "aws-cloud-engineer-journey"
    Week      = "9"
    ManagedBy = "terraform"
  }
}

# The VPC module strips every rule from the VPC's default security group, so the
# task gets its own: 8080 in for the curl test, all traffic out to pull from ECR.
resource "aws_security_group" "property_api" {
  name        = "property-api-task-sg"
  description = "PropertyLite Fargate task"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "PropertyLite HTTP"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---------------------------------------------------------------------------
# Image registry. force_delete lets `terraform destroy` remove it even with images inside.
# ---------------------------------------------------------------------------
resource "aws_ecr_repository" "property_api" {
  name         = "property-api"
  force_delete = true
}

# Container stdout/stderr goes here (useful for Debug Lab 9.2)
resource "aws_cloudwatch_log_group" "property_api" {
  name              = "/ecs/property-api"
  retention_in_days = 1
}

# ---------------------------------------------------------------------------
# ECS
# ---------------------------------------------------------------------------
resource "aws_ecs_cluster" "training" {
  name = "training-cluster"

  # Week 11 (Debug Lab 11.3): Container Insights is off by default, which leaves
  # the dashboard saying "No data available". Turned on here, in code.
  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_iam_role" "ecs_execution" {
  name = "ecs-task-execution-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_ecs_task_definition" "property_api" {
  family                   = "property-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.ecs_execution.arn

  container_definitions = jsonencode([{
    name         = "property-api"
    image        = "${aws_ecr_repository.property_api.repository_url}:latest"
    essential    = true
    portMappings = [{ containerPort = 8080, hostPort = 8080, protocol = "tcp" }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.property_api.name
        "awslogs-region"        = "us-east-1"
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])
}

resource "aws_ecs_service" "property_api" {
  name            = "property-api-service"
  cluster         = aws_ecs_cluster.training.id
  task_definition = aws_ecs_task_definition.property_api.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = module.vpc.public_subnets
    security_groups  = [aws_security_group.property_api.id]
    assign_public_ip = true
  }

  depends_on = [aws_iam_role_policy_attachment.ecs_execution]
}

output "ecr_repository_url" {
  value = aws_ecr_repository.property_api.repository_url
}

output "cluster_name" {
  value = aws_ecs_cluster.training.name
}

output "service_name" {
  value = aws_ecs_service.property_api.name
}
