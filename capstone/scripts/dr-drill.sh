#!/usr/bin/env bash
# DR drill (depth item 4). Two phases, both with a request probe running against
# prod the whole time.
#   Phase A: kill every live task in us-east-1a. ECS replaces them.
#   Phase B: "lose" AZ a's network: a deny-all NACL on the AZ-a private app
#            subnet, then evacuate the service to AZ b only (the runbook step),
#            measure time back to full capacity, then undo everything.
#   PHASE=A dr-drill.sh | PHASE=B dr-drill.sh | dr-drill.sh (both)
set -euo pipefail
source "$(dirname "$0")/lib.sh"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOGFILE="$EVIDENCE_DIR/dr-drill-$STAMP.log"
PHASE=${PHASE:-AB}
discover
DESIRED=$(aws ecs describe-services --cluster $CLUSTER --services $LIVE_SVC --query 'services[0].desiredCount' --output text)
log "=== DR drill: live=$LIVE_SVC desired=$DESIRED alb=$ALB_DNS ==="

python3 "$HERE/probe.py" "http://$ALB_DNS/properties/R100001" --rate 5 --duration 0 --quiet \
  --out "$EVIDENCE_DIR/dr-probe-$STAMP.csv" > "$EVIDENCE_DIR/dr-probe-$STAMP.txt" 2>&1 &
PROBE=$!
trap 'kill -INT $PROBE 2>/dev/null || true' EXIT
sleep 20

tasks_by_az() {
  for t in $(aws ecs list-tasks --cluster $CLUSTER --service-name $LIVE_SVC --desired-status RUNNING --query 'taskArns' --output text); do
    aws ecs describe-tasks --cluster $CLUSTER --tasks $t --query 'tasks[0].[taskArn,availabilityZone,lastStatus]' --output text
  done
}

wait_full() { # until running == desired and healthy targets == desired; prints seconds
  local t0=$1
  while :; do
    r=$(aws ecs describe-services --cluster $CLUSTER --services $LIVE_SVC --query 'services[0].runningCount' --output text)
    h=$(healthy_count "$LIVE_TG")
    [ "$r" -ge "$DESIRED" ] && [ "$h" -ge "$DESIRED" ] && break
    sleep 5
  done
  echo $(( $(epoch) - t0 ))
}

if [[ $PHASE == *A* ]]; then
  log "--- Phase A: stop all live tasks in us-east-1a ---"
  tasks_by_az | tee -a "$LOGFILE"
  T0=$(epoch)
  for t in $(tasks_by_az | awk '$2=="us-east-1a"{print $1}'); do
    aws ecs stop-task --cluster $CLUSTER --task $t --reason "DR drill: AZ a failure" >/dev/null
    log "stopped ${t##*/}"
  done
  log "Phase A RTO (back to $DESIRED healthy): $(wait_full $T0)s"
  tasks_by_az | tee -a "$LOGFILE"
  sleep 30
fi

if [[ $PHASE == *B* ]]; then
  log "--- Phase B: network-isolate the AZ-a private app subnet ---"
  VPC=$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=propertylite-vpc --query 'Vpcs[0].VpcId' --output text)
  SUB_A=$(aws ec2 describe-subnets --filters Name=vpc-id,Values=$VPC Name=tag:Tier,Values=private-app Name=availability-zone,Values=us-east-1a --query 'Subnets[0].SubnetId' --output text)
  SUB_B=$(aws ec2 describe-subnets --filters Name=vpc-id,Values=$VPC Name=tag:Tier,Values=private-app Name=availability-zone,Values=us-east-1b --query 'Subnets[0].SubnetId' --output text)
  SG=$(aws ecs describe-services --cluster $CLUSTER --services $LIVE_SVC --query 'services[0].networkConfiguration.awsvpcConfiguration.securityGroups[0]' --output text)
  ASSOC=$(aws ec2 describe-network-acls --filters Name=association.subnet-id,Values=$SUB_A --query "NetworkAcls[0].Associations[?SubnetId=='$SUB_A'].NetworkAclAssociationId" --output text)
  ORIG_ACL=$(aws ec2 describe-network-acls --filters Name=association.subnet-id,Values=$SUB_A --query 'NetworkAcls[0].NetworkAclId' --output text)
  # A brand-new NACL has only the implicit deny-all rules.
  DENY_ACL=$(aws ec2 create-network-acl --vpc-id $VPC --tag-specifications 'ResourceType=network-acl,Tags=[{Key=Name,Value=dr-drill-deny-all},{Key=Project,Value=propertylite-capstone}]' --query NetworkAcl.NetworkAclId --output text)
  restore_net() {
    if [ -n "${NEW_ASSOC:-}" ]; then
      aws ec2 replace-network-acl-association --association-id $NEW_ASSOC --network-acl-id $ORIG_ACL >/dev/null && log "subnet A back on $ORIG_ACL"
      NEW_ASSOC=""
    fi
    aws ec2 delete-network-acl --network-acl-id $DENY_ACL 2>/dev/null && log "deleted $DENY_ACL" || true
  }
  trap 'restore_net; kill -INT $PROBE 2>/dev/null || true' EXIT

  T0=$(epoch)
  NEW_ASSOC=$(aws ec2 replace-network-acl-association --association-id $ASSOC --network-acl-id $DENY_ACL --query NewAssociationId --output text)
  log "FAILURE INJECTED: $SUB_A (us-east-1a) now on deny-all $DENY_ACL"

  # Watch the ALB notice.
  while :; do h=$(healthy_count "$LIVE_TG"); [ "$h" -lt "$DESIRED" ] && break; sleep 2; done
  log "ALB marked AZ-a targets unhealthy after $(( $(epoch) - T0 ))s (healthy now $h)"

  # Runbook step: evacuate AZ a, run only in AZ b.
  T_EVAC=$(epoch)
  aws ecs update-service --cluster $CLUSTER --service $LIVE_SVC \
    --network-configuration "awsvpcConfiguration={subnets=[$SUB_B],securityGroups=[$SG],assignPublicIp=DISABLED}" >/dev/null
  log "EVACUATE: $LIVE_SVC limited to $SUB_B (us-east-1b), $(( T_EVAC - T0 ))s after failure"
  aws ecs wait services-stable --cluster $CLUSTER --services $LIVE_SVC
  log "Phase B RTO (failure -> $DESIRED healthy tasks, all in AZ b): $(wait_full $T0)s"
  tasks_by_az | tee -a "$LOGFILE"

  log "--- recovery: AZ a is back ---"
  restore_net
  aws ecs update-service --cluster $CLUSTER --service $LIVE_SVC \
    --network-configuration "awsvpcConfiguration={subnets=[$SUB_A,$SUB_B],securityGroups=[$SG],assignPublicIp=DISABLED}" >/dev/null
  aws ecs wait services-stable --cluster $CLUSTER --services $LIVE_SVC
  log "service spread back over both AZs"
  tasks_by_az | tee -a "$LOGFILE"
fi

sleep 15
kill -INT $PROBE; wait $PROBE 2>/dev/null || true
trap - EXIT
log "--- probe (5 req/s against /properties/R100001 the whole time) ---"
tee -a "$LOGFILE" < "$EVIDENCE_DIR/dr-probe-$STAMP.txt"
log "=== DR drill complete. Log: $LOGFILE ==="
