resource "aws_lb" "app" {
  name                       = "${var.name}-alb"
  load_balancer_type         = "application"
  internal                   = false
  subnets                    = module.vpc.public_subnets
  security_groups            = [aws_security_group.alb.id]
  drop_invalid_header_fields = true
  idle_timeout               = 30
}

# Two identical target groups. Whichever one the :80 listener points at is
# "live"; the other is "idle" and sits behind the :8080 test listener.
resource "aws_lb_target_group" "color" {
  for_each = toset(["blue", "green"])

  name        = "pl-${each.key}"
  port        = 8080
  protocol    = "HTTP"
  target_type = "ip" # Fargate awsvpc tasks register by IP
  vpc_id      = module.vpc.vpc_id

  deregistration_delay = 30 # default 300s makes every deploy 5 min slower

  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }

  tags = { Color = each.key }
}

# Prod. Created pointing at blue; after that the pipeline flips it, so
# Terraform ignores default_action (otherwise every apply would undo a deploy).
resource "aws_lb_listener" "prod" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.color["blue"].arn
  }

  lifecycle {
    ignore_changes = [default_action]
  }
}

# Pre-cutover test listener: always points at the idle color.
resource "aws_lb_listener" "test" {
  load_balancer_arn = aws_lb.app.arn
  port              = 8080
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.color["green"].arn
  }

  lifecycle {
    ignore_changes = [default_action]
  }
}
