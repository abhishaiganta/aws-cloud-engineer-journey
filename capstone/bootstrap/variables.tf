variable "region" {
  type    = string
  default = "us-east-1"
}

variable "github_owner" {
  description = "GitHub user that owns the repo"
  type        = string
  default     = "abhishaiganta"
}

variable "github_repo" {
  type    = string
  default = "aws-cloud-engineer-journey"
}

variable "github_owner_id" {
  description = "Immutable GitHub owner ID. GitHub now puts it in the OIDC sub claim (found via CloudTrail in Week 10)."
  type        = string
  default     = "235392252"
}

variable "github_repo_id" {
  description = "Immutable GitHub repository ID, also part of the new sub format."
  type        = string
  default     = "1416723464"
}

variable "ecr_repo_name" {
  type    = string
  default = "property-api"
}

variable "budget_email" {
  description = "Where the monthly budget alert goes. Set in terraform.tfvars (gitignored)."
  type        = string
}

variable "budget_limit_usd" {
  type    = string
  default = "5"
}
