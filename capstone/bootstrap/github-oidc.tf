# The OIDC provider and deploy role were clicked into existence in Week 10.
# These import blocks adopt them into Terraform instead of recreating them, so
# nothing in the capstone exists outside code. Once imported they are no-ops.
import {
  to = aws_iam_openid_connect_provider.github
  id = "arn:aws:iam::722160255251:oidc-provider/token.actions.githubusercontent.com"
}

import {
  to = aws_iam_role.github_deploy
  id = "github-actions-deploy-role"
}

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["ab9d0263244dd0326eb67015705a667e79cfe998"] # AWS no longer checks it for GitHub, kept to match reality
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  # Both sub formats: the classic one and the new one with immutable owner/repo IDs.
  github_subs = [
    "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repo}@${var.github_repo_id}:*",
    "repo:${var.github_owner}/${var.github_repo}:*",
  ]
}

resource "aws_iam_role" "github_deploy" {
  name        = "github-actions-deploy-role"
  description = "Assumed by GitHub Actions (OIDC) to deploy PropertyLite. No long-lived keys."
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike   = { "token.actions.githubusercontent.com:sub" = local.github_subs }
      }
    }]
  })
}

# Least-privilege replacement for the two broad managed policies used in Week 10
# (AmazonECS_FullAccess + AmazonEC2ContainerRegistryPowerUser). The pipeline can
# only: push to one ECR repo, register task definitions, update the two
# PropertyLite services, flip listeners on the PropertyLite ALB, and pass the two
# ECS roles to ECS. It cannot create, delete or touch anything else.
resource "aws_iam_role_policy" "github_deploy" {
  name = "propertylite-deploy"
  role = aws_iam_role.github_deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "EcrPushPullOneRepo"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload",
          "ecr:DescribeImages", "ecr:DescribeRepositories", "ecr:GetDownloadUrlForLayer",
          "ecr:InitiateLayerUpload", "ecr:PutImage", "ecr:UploadLayerPart"
        ]
        Resource = aws_ecr_repository.app.arn
      },
      {
        Sid    = "EcsReadAndRegister"
        Effect = "Allow"
        # These ECS actions don't support resource-level scoping.
        Action = [
          "ecs:DescribeTaskDefinition", "ecs:RegisterTaskDefinition",
          "ecs:ListTasks", "ecs:DescribeTasks"
        ]
        Resource = "*"
      },
      {
        Sid      = "EcsUpdateOurServicesOnly"
        Effect   = "Allow"
        Action   = ["ecs:DescribeServices", "ecs:UpdateService"]
        Resource = "arn:aws:ecs:${var.region}:${local.account_id}:service/training-cluster/property-api-*"
      },
      {
        Sid    = "ElbRead"
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:DescribeLoadBalancers", "elasticloadbalancing:DescribeListeners",
          "elasticloadbalancing:DescribeTargetGroups", "elasticloadbalancing:DescribeTargetHealth",
          "elasticloadbalancing:DescribeRules"
        ]
        Resource = "*"
      },
      {
        Sid      = "FlipListenersOnOurAlbOnly"
        Effect   = "Allow"
        Action   = "elasticloadbalancing:ModifyListener"
        Resource = "arn:aws:elasticloadbalancing:${var.region}:${local.account_id}:listener/app/propertylite-alb/*"
      },
      {
        Sid    = "PassOnlyTheEcsRoles"
        Effect = "Allow"
        Action = "iam:PassRole"
        Resource = [
          "arn:aws:iam::${local.account_id}:role/propertylite-ecs-execution",
          "arn:aws:iam::${local.account_id}:role/propertylite-ecs-task"
        ]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      }
    ]
  })
}

# Terraform owns the full list of managed policies on this role: an empty list
# detaches the two broad ones attached by hand in Week 10.
resource "aws_iam_role_policy_attachments_exclusive" "github_deploy" {
  role_name   = aws_iam_role.github_deploy.name
  policy_arns = []
}
