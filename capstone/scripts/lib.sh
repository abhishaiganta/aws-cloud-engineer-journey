# Shared helpers for the capstone scripts. Source it, don't run it.
export AWS_PAGER=""
export AWS_REGION=${AWS_REGION:-us-east-1}
CLUSTER=training-cluster
ALB_NAME=propertylite-alb
DB_ID=propertylite-db
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EVIDENCE_DIR="$HERE/../docs/evidence"
mkdir -p "$EVIDENCE_DIR"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
epoch() { date -u +%s; }
log() { echo "[$(ts)] $*" | tee -a "${LOGFILE:-/dev/null}"; }
die() { log "ERROR: $*"; exit 1; }

# Fills ALB_ARN ALB_DNS PROD_LISTENER TEST_LISTENER LIVE IDLE LIVE_TG IDLE_TG LIVE_SVC IDLE_SVC
discover() {
  ALB_ARN=$(aws elbv2 describe-load-balancers --names $ALB_NAME --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null) || die "ALB $ALB_NAME not found (is infra applied?)"
  ALB_DNS=$(aws elbv2 describe-load-balancers --load-balancer-arns $ALB_ARN --query 'LoadBalancers[0].DNSName' --output text)
  PROD_LISTENER=$(aws elbv2 describe-listeners --load-balancer-arn $ALB_ARN --query 'Listeners[?Port==`80`].ListenerArn' --output text)
  TEST_LISTENER=$(aws elbv2 describe-listeners --load-balancer-arn $ALB_ARN --query 'Listeners[?Port==`8080`].ListenerArn' --output text)
  LIVE_TG=$(aws elbv2 describe-listeners --listener-arns $PROD_LISTENER --query 'Listeners[0].DefaultActions[0].TargetGroupArn' --output text)
  local n; n=$(aws elbv2 describe-target-groups --target-group-arns $LIVE_TG --query 'TargetGroups[0].TargetGroupName' --output text)
  LIVE=${n#pl-}; if [ "$LIVE" = blue ]; then IDLE=green; else IDLE=blue; fi
  IDLE_TG=$(aws elbv2 describe-target-groups --names pl-$IDLE --query 'TargetGroups[0].TargetGroupArn' --output text)
  LIVE_SVC=property-api-$LIVE; IDLE_SVC=property-api-$IDLE
}

healthy_count() { # <tg-arn>
  aws elbv2 describe-target-health --target-group-arn "$1" --query 'length(TargetHealthDescriptions[?TargetHealth.State==`healthy`])' --output text
}

bastion_id() {
  aws ec2 describe-instances --filters Name=tag:Name,Values=propertylite-bastion Name=instance-state-name,Values=running \
    --query 'Reservations[0].Instances[0].InstanceId' --output text
}

db_secret_arn() {
  aws rds describe-db-instances --db-instance-identifier ${1:-$DB_ID} --query 'DBInstances[0].MasterUserSecret.SecretArn' --output text
}

db_endpoint() {
  aws rds describe-db-instances --db-instance-identifier ${1:-$DB_ID} --query 'DBInstances[0].Endpoint.Address' --output text
}
