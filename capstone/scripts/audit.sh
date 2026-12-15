#!/usr/bin/env bash
# End-of-session leak audit. Prints every billable or leftover resource type in
# us-east-1. Expected survivors after teardown: bootstrap items only
# (state bucket, ECR repo property-api, OIDC provider + deploy role, budgets).
# Usage: capstone/scripts/audit.sh
set -uo pipefail
export AWS_PAGER=""
R=${AWS_REGION:-us-east-1}
a() { aws --region "$R" "$@" 2>&1; }

section() {
  local title=$1; shift
  local out; out=$("$@" | sed '/^\s*$/d; /^None$/d')
  if [ -z "$out" ]; then printf '%-34s none\n' "$title"
  else printf '%-34s FOUND\n' "$title"; echo "$out" | sed 's/^/    /'; fi
}

echo "AWS leak audit, region $R, $(date -u +%FT%TZ)"
echo "------------------------------------------------------------"
section "EC2 instances (not terminated)" a ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].[InstanceId,InstanceType,State.Name,Tags[?Key==`Name`]|[0].Value]' --output text
section "EBS volumes"               a ec2 describe-volumes --query 'Volumes[].[VolumeId,Size,State]' --output text
section "EBS snapshots (self)"      a ec2 describe-snapshots --owner-ids self --query 'Snapshots[].[SnapshotId,VolumeSize,StartTime]' --output text
section "AMIs (self)"               a ec2 describe-images --owners self --query 'Images[].[ImageId,Name]' --output text
section "NAT gateways"              a ec2 describe-nat-gateways --filter Name=state,Values=pending,available,deleting --query 'NatGateways[].[NatGatewayId,State,SubnetId]' --output text
section "Elastic IPs"               a ec2 describe-addresses --query 'Addresses[].[PublicIp,AllocationId,AssociationId]' --output text
section "Non-default VPCs"          a ec2 describe-vpcs --filters Name=is-default,Values=false --query 'Vpcs[].[VpcId,CidrBlock,Tags[?Key==`Name`]|[0].Value]' --output text
section "VPC endpoints"             a ec2 describe-vpc-endpoints --query 'VpcEndpoints[].[VpcEndpointId,ServiceName]' --output text
section "Load balancers"            a elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,State.Code]' --output text
section "Target groups"             a elbv2 describe-target-groups --query 'TargetGroups[].TargetGroupName' --output text
section "Auto Scaling groups"       a autoscaling describe-auto-scaling-groups --query 'AutoScalingGroups[].AutoScalingGroupName' --output text
section "ECS clusters"              a ecs list-clusters --query 'clusterArns' --output text
for c in $(aws --region "$R" ecs list-clusters --query 'clusterArns' --output text 2>/dev/null); do
  section "  services in ${c##*/}"  a ecs list-services --cluster "$c" --query 'serviceArns' --output text
done
section "ECS task defs (ACTIVE)"    bash -c "aws --region $R ecs list-task-definitions --status ACTIVE --query 'taskDefinitionArns' --output text | tr '\t' '\n' | sed 's#.*/##' | sort | uniq -c | head -20"
section "ECR repositories"          a ecr describe-repositories --query 'repositories[].repositoryName' --output text
section "RDS instances"             a rds describe-db-instances --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceStatus,DBInstanceClass]' --output text
section "RDS manual snapshots"      a rds describe-db-snapshots --snapshot-type manual --query 'DBSnapshots[].[DBSnapshotIdentifier,AllocatedStorage,SnapshotCreateTime]' --output text
section "RDS retained auto backups" a rds describe-db-instance-automated-backups --query 'DBInstanceAutomatedBackups[].[DBInstanceIdentifier,Status]' --output text
section "RDS subnet groups"         a rds describe-db-subnet-groups --query 'DBSubnetGroups[?DBSubnetGroupName!=`default`].DBSubnetGroupName' --output text
section "DynamoDB tables"           a dynamodb list-tables --query 'TableNames' --output text
section "Lambda functions"          a lambda list-functions --query 'Functions[].FunctionName' --output text
section "API Gateway HTTP APIs"     a apigatewayv2 get-apis --query 'Items[].[Name,ApiId]' --output text
section "API Gateway REST APIs"     a apigateway get-rest-apis --query 'items[].[name,id]' --output text
section "SQS queues"                a sqs list-queues --query 'QueueUrls' --output text
section "SNS topics"                a sns list-topics --query 'Topics[].TopicArn' --output text
section "CloudWatch alarms"         a cloudwatch describe-alarms --query 'MetricAlarms[].[AlarmName,StateValue]' --output text
section "CloudWatch dashboards"     a cloudwatch list-dashboards --query 'DashboardEntries[].DashboardName' --output text
section "Secrets Manager secrets"   a secretsmanager list-secrets --query 'SecretList[].Name' --output text
section "Log groups"                a logs describe-log-groups --query 'logGroups[].[logGroupName,storedBytes]' --output text
section "S3 buckets (global)"       a s3api list-buckets --query 'Buckets[].Name' --output text
section "IAM roles (non-service)"   a iam list-roles --query 'Roles[?!starts_with(Path,`/aws-service-role/`)].RoleName' --output text
echo "------------------------------------------------------------"
echo "Expected after teardown: S3 my-training-bucket-abhishaisd + state bucket, ECR property-api,"
echo "IAM role github-actions-deploy-role, RDS snapshot propertylite-seed (+ budgets)."
echo "Inactive task definitions are free. Anything else is a leak."
