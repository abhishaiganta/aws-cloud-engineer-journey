# Remote state in the bootstrap bucket. use_lockfile = S3-native locking
# (a .tflock object next to the state), so no DynamoDB lock table is needed.
terraform {
  backend "s3" {
    bucket       = "propertylite-tfstate-722160255251"
    key          = "infra/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
