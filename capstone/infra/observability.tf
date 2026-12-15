# Week 11's dashboard and alarm, pointed at the capstone's real names.

resource "aws_sns_topic" "alerts" {
  name = "training-alerts"
}

# Email subscriptions need a click in the inbox after every rebuild.
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  cluster   = aws_ecs_cluster.main.name
  alb_dim   = aws_lb.app.arn_suffix
  tg_dims   = { for c in local.colors : c => aws_lb_target_group.color[c].arn_suffix }
  db_id     = aws_db_instance.main.identifier
  alarm_sns = [aws_sns_topic.alerts.arn]
}

# The handbook's alarm. Blue and green swap roles on every deploy, so instead of
# pinning it to one service name it watches MAX(blue CPU, green CPU): whichever
# color is live, more than 70% for 2 x 60s fires it.
resource "aws_cloudwatch_metric_alarm" "high_cpu" {
  alarm_name          = "high-cpu-property-api"
  alarm_description   = "ECS CPU > 70% for 2 consecutive minutes on the live PropertyLite service"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  threshold           = 70
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_sns
  ok_actions          = local.alarm_sns

  metric_query {
    id          = "maxcpu"
    expression  = "MAX([blue, green])"
    label       = "Max CPU across colors"
    return_data = true
  }

  dynamic "metric_query" {
    for_each = local.colors
    content {
      id = metric_query.value
      metric {
        namespace   = "AWS/ECS"
        metric_name = "CPUUtilization"
        period      = 60
        stat        = "Average"
        dimensions = {
          ClusterName = local.cluster
          ServiceName = aws_ecs_service.color[metric_query.value].name
        }
      }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "propertylite-target-5xx"
  alarm_description   = "More than 5 target 5xx responses in a minute, 2 minutes running"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  dimensions          = { LoadBalancer = local.alb_dim }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_sns
  ok_actions          = local.alarm_sns
}

resource "aws_cloudwatch_metric_alarm" "unhealthy" {
  for_each            = local.colors
  alarm_name          = "propertylite-unhealthy-${each.key}"
  alarm_description   = "Any unhealthy target in the ${each.key} target group"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = local.alb_dim, TargetGroup = local.tg_dims[each.key] }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_sns
  ok_actions          = local.alarm_sns
}

resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  alarm_name          = "propertylite-rds-cpu"
  alarm_description   = "RDS CPU > 80% for 5 minutes"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = local.db_id }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 5
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_sns
  ok_actions          = local.alarm_sns
}

resource "aws_cloudwatch_metric_alarm" "rds_storage" {
  alarm_name          = "propertylite-rds-free-storage"
  alarm_description   = "Less than 2 GiB free on the RDS volume"
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = local.db_id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 2147483648
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_sns
  ok_actions          = local.alarm_sns
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "training-dashboard"
  dashboard_body = jsonencode({
    widgets = [
      {
        type       = "text", x = 0, y = 0, width = 24, height = 1
        properties = { markdown = "## PropertyLite prod: ALB -> ECS Fargate (blue/green) -> RDS MySQL 8.4" }
      },
      {
        type = "metric", x = 0, y = 1, width = 8, height = 6
        properties = {
          title       = "ECS CPU Utilization (%)"
          region      = var.region, period = 60, stat = "Average", view = "timeSeries"
          metrics     = [for c in local.colors : ["AWS/ECS", "CPUUtilization", "ServiceName", aws_ecs_service.color[c].name, "ClusterName", local.cluster, { label = c }]]
          annotations = { horizontal = [{ label = "alarm 70%", value = 70 }] }
          yAxis       = { left = { min = 0, max = 100 } }
        }
      },
      {
        type = "metric", x = 8, y = 1, width = 8, height = 6
        properties = {
          title   = "ECS Memory Utilization (%)"
          region  = var.region, period = 60, stat = "Average", view = "timeSeries"
          metrics = [for c in local.colors : ["AWS/ECS", "MemoryUtilization", "ServiceName", aws_ecs_service.color[c].name, "ClusterName", local.cluster, { label = c }]]
          yAxis   = { left = { min = 0, max = 100 } }
        }
      },
      {
        type = "metric", x = 16, y = 1, width = 8, height = 6
        properties = {
          title   = "Running tasks (Container Insights)"
          region  = var.region, period = 60, stat = "Average", view = "timeSeries"
          metrics = [for c in local.colors : ["ECS/ContainerInsights", "RunningTaskCount", "ServiceName", aws_ecs_service.color[c].name, "ClusterName", local.cluster, { label = c }]]
        }
      },
      {
        type = "metric", x = 0, y = 7, width = 8, height = 6
        properties = {
          title  = "ALB requests and 5xx (per minute)"
          region = var.region, period = 60, stat = "Sum", view = "timeSeries"
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", local.alb_dim, { label = "requests" }],
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", local.alb_dim, { label = "target 5xx" }],
            ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", local.alb_dim, { label = "ALB 5xx" }],
          ]
        }
      },
      {
        type = "metric", x = 8, y = 7, width = 8, height = 6
        properties = {
          title   = "Target response time p95 (s)"
          region  = var.region, period = 60, stat = "p95", view = "timeSeries"
          metrics = [["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", local.alb_dim, { label = "p95" }]]
        }
      },
      {
        type = "metric", x = 16, y = 7, width = 8, height = 6
        properties = {
          title   = "Healthy hosts per target group"
          region  = var.region, period = 60, stat = "Minimum", view = "timeSeries"
          metrics = [for c in local.colors : ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", local.tg_dims[c], "LoadBalancer", local.alb_dim, { label = c }]]
        }
      },
      {
        type = "metric", x = 0, y = 13, width = 8, height = 6
        properties = {
          title   = "RDS CPU (%)"
          region  = var.region, period = 60, stat = "Average", view = "timeSeries"
          metrics = [["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", local.db_id]]
        }
      },
      {
        type = "metric", x = 8, y = 13, width = 8, height = 6
        properties = {
          title   = "RDS connections"
          region  = var.region, period = 60, stat = "Maximum", view = "timeSeries"
          metrics = [["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", local.db_id]]
        }
      },
      {
        type = "metric", x = 16, y = 13, width = 8, height = 6
        properties = {
          title   = "RDS free storage (bytes)"
          region  = var.region, period = 300, stat = "Minimum", view = "timeSeries"
          metrics = [["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", local.db_id]]
        }
      },
      {
        type = "alarm", x = 0, y = 19, width = 24, height = 3
        properties = {
          title = "Alarms"
          alarms = concat(
            [aws_cloudwatch_metric_alarm.high_cpu.arn, aws_cloudwatch_metric_alarm.alb_5xx.arn,
            aws_cloudwatch_metric_alarm.rds_cpu.arn, aws_cloudwatch_metric_alarm.rds_storage.arn],
            [for c in local.colors : aws_cloudwatch_metric_alarm.unhealthy[c].arn]
          )
        }
      }
    ]
  })
}
