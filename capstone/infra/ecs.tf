data "aws_ecr_repository" "app" {
  name = var.ecr_repo_name # created and kept by bootstrap/
}

locals {
  colors    = toset(["blue", "green"])
  image     = "${data.aws_ecr_repository.app.repository_url}:${var.image_tag}"
  db_secret = aws_db_instance.main.master_user_secret[0].secret_arn
  log_group = "/ecs/property-api"
}

# Container Insights writes to this group. If AWS creates it implicitly,
# `terraform destroy` leaves it behind (found by audit.sh), so Terraform owns it.
resource "aws_cloudwatch_log_group" "container_insights" {
  name              = "/aws/ecs/containerinsights/training-cluster/performance"
  retention_in_days = 1
}

resource "aws_ecs_cluster" "main" {
  name       = "training-cluster"
  depends_on = [aws_cloudwatch_log_group.container_insights]

  # Off by default. Without it the Week 11 dashboard shows "No data" (Debug Lab 11.3).
  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = local.log_group
  retention_in_days = var.log_retention_days
}

# ------------------------------------------------------------------- roles ---

data "aws_iam_policy_document" "ecs_tasks_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:*"]
    }
  }
}

# Execution role = what the ECS agent uses BEFORE the app starts:
# pull the image, create log streams, and fetch the DB password.
resource "aws_iam_role" "execution" {
  name               = "${var.name}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_trust.json
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_db_secret" {
  name = "read-db-secret"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "OnlyTheRdsManagedSecret"
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = local.db_secret
    }]
  })
}

# Task role = what the running app process can do: re-read its own DB secret
# after a rotation, plus the SSM channel ECS Exec needs.
resource "aws_iam_role" "task" {
  name               = "${var.name}-ecs-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_trust.json
}

resource "aws_iam_role_policy" "task_db_secret" {
  name = "reread-db-secret"
  role = aws_iam_role.task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "OnlyTheRdsManagedSecret"
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = local.db_secret
    }]
  })
}

resource "aws_iam_role_policy" "task_exec" {
  name = "ecs-exec"
  role = aws_iam_role.task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"
      ]
      Resource = "*"
    }]
  })
}

# ---------------------------------------------------------- task definition ---

resource "aws_ecs_task_definition" "app" {
  family                   = "property-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name         = "property-api"
    image        = local.image
    essential    = true
    portMappings = [{ containerPort = 8080, protocol = "tcp" }]

    # Plain config only. No password here: see `secrets` below.
    environment = [
      { name = "DB_HOST", value = aws_db_instance.main.address },
      { name = "DB_PORT", value = tostring(aws_db_instance.main.port) },
      { name = "DB_NAME", value = "training_data" },
      { name = "DB_USER", value = aws_db_instance.main.username },
      # The ARN only, so the app can re-read the password after a rotation.
      { name = "DB_SECRET_ARN", value = local.db_secret },
    ]

    # ECS fetches the `password` key of the RDS-managed secret at task start and
    # injects it as an env var. It never appears in the task definition, the
    # image, Terraform variables or the state.
    secrets = [{
      name      = "DB_PASSWORD"
      valueFrom = "${local.db_secret}:password::"
    }]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.app.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])
}

# ----------------------------------------------------------------- services ---

resource "aws_ecs_service" "color" {
  for_each = local.colors

  name                   = "property-api-${each.key}"
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.app.arn
  desired_count          = each.key == "blue" ? var.live_desired_count : var.standby_desired_count
  launch_type            = "FARGATE"
  enable_execute_command = true
  propagate_tags         = "SERVICE"

  # Found in the DR drill: after AZ a came back, both tasks stayed in AZ b.
  # With rebalancing on, ECS moves tasks back to an even AZ spread by itself.
  availability_zone_rebalancing = "ENABLED"

  health_check_grace_period_seconds  = 30
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  # A task def that never gets healthy is rolled back automatically.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = module.vpc.private_subnets # both AZs
    security_groups  = [aws_security_group.task.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.color[each.key].arn
    container_name   = "property-api"
    container_port   = 8080
  }

  tags = { Color = each.key }

  # The pipeline owns the running revision and the task counts after creation.
  lifecycle {
    ignore_changes = [task_definition, desired_count]
  }

  depends_on = [aws_lb_listener.prod, aws_lb_listener.test, aws_iam_role_policy.execution_db_secret]
}

# ----------------------------------------------------- service auto scaling ---
# Mirrors Week 6's target tracking (50% CPU), now on Fargate tasks.
# Scale-in is disabled so the scaler never shrinks the live color below the 2
# tasks the pipeline sets (the idle color sits at 1 and has no load to scale on).

resource "aws_appautoscaling_target" "color" {
  for_each           = local.colors
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.color[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = 1
  max_capacity       = 4
}

resource "aws_appautoscaling_policy" "cpu" {
  for_each           = local.colors
  name               = "cpu50-${each.key}"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.color[each.key].service_namespace
  resource_id        = aws_appautoscaling_target.color[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.color[each.key].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = 50
    disable_scale_in   = true
    scale_out_cooldown = 60
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}
