output "alb_dns_name" {
  value = aws_lb.app.dns_name
}

output "prod_url" {
  value = "http://${aws_lb.app.dns_name}"
}

output "test_url" {
  value = "http://${aws_lb.app.dns_name}:8080"
}

output "cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "services" {
  value = { for c, s in aws_ecs_service.color : c => s.name }
}

output "target_groups" {
  value = { for c, tg in aws_lb_target_group.color : c => tg.arn }
}

output "prod_listener_arn" {
  value = aws_lb_listener.prod.arn
}

output "test_listener_arn" {
  value = aws_lb_listener.test.arn
}

output "db_identifier" {
  value = aws_db_instance.main.identifier
}

output "db_endpoint" {
  value = aws_db_instance.main.address
}

# The ARN is not secret; the value behind it is.
output "db_secret_arn" {
  value = local.db_secret
}

output "private_subnets" {
  value = module.vpc.private_subnets
}

output "task_security_group" {
  value = aws_security_group.task.id
}

output "bastion_instance_id" {
  value = var.enable_bastion ? aws_instance.bastion[0].id : null
}

output "sns_topic_arn" {
  value = aws_sns_topic.alerts.arn
}
