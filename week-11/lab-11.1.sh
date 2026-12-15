#!/usr/bin/env bash
# Lab 11.1, done entirely from the CLI against the Week 9 stack.
# Run step by step (each step is a function):  ./lab-11.1.sh up | image | observe | load | status | down
set -euo pipefail
export AWS_PAGER="" AWS_REGION=us-east-1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REG=$ACCOUNT.dkr.ecr.us-east-1.amazonaws.com
EMAIL=${ALERT_EMAIL:-}

task_ip() {
  local t eni
  t=$(aws ecs list-tasks --cluster training-cluster --service-name property-api-service --query 'taskArns[0]' --output text)
  eni=$(aws ecs describe-tasks --cluster training-cluster --tasks "$t" --query "tasks[0].attachments[0].details[?name=='networkInterfaceId'].value" --output text)
  aws ec2 describe-network-interfaces --network-interface-ids "$eni" --query 'NetworkInterfaces[0].Association.PublicIp' --output text
}

case ${1:-} in
up)      # Week 9 stack, now with Container Insights on
  cd "$ROOT/week-09" && terraform init -input=false && terraform apply ;;
image)   # put the current PropertyLite image (CSV mode, no DB_HOST) in the fresh ECR repo and roll the service
  aws ecr get-login-password | docker login --username AWS --password-stdin $REG
  docker build --build-arg GIT_SHA=$(git -C "$ROOT" rev-parse HEAD) -t $REG/property-api:latest "$ROOT/propertylite"
  docker push $REG/property-api:latest
  aws ecs update-service --cluster training-cluster --service property-api-service --force-new-deployment >/dev/null
  aws ecs wait services-stable --cluster training-cluster --services property-api-service
  aws ecs describe-services --cluster training-cluster --services property-api-service --query 'services[0].runningCount'
  curl -s http://$(task_ip):8080/health; echo ;;
observe) # dashboard + topic + subscription + the handbook alarm, exactly as written
  [ -n "$EMAIL" ] || { echo "set ALERT_EMAIL"; exit 1; }
  aws cloudwatch put-dashboard --dashboard-name training-dashboard --dashboard-body file://$ROOT/week-11/dashboard.json
  TOPIC=$(aws sns create-topic --name training-alerts --query TopicArn --output text)
  aws sns subscribe --topic-arn $TOPIC --protocol email --notification-endpoint "$EMAIL" >/dev/null
  echo "confirm the subscription email, then continue"
  aws cloudwatch put-metric-alarm \
    --alarm-name high-cpu-property-api \
    --namespace AWS/ECS \
    --metric-name CPUUtilization \
    --dimensions Name=ServiceName,Value=property-api-service Name=ClusterName,Value=training-cluster \
    --statistic Average --period 60 --evaluation-periods 2 --threshold 70 \
    --comparison-operator GreaterThanThreshold \
    --alarm-actions $TOPIC --ok-actions $TOPIC
  aws cloudwatch describe-alarms --alarm-names high-cpu-property-api --query 'MetricAlarms[0].[AlarmName,StateValue]' --output text ;;
load)    # Fargate has no SSH, so instead of Week 6's `stress` I push CPU with HTTP load
  python3 "$ROOT/capstone/scripts/load.py" "http://$(task_ip):8080/properties" --concurrency ${C:-60} --duration ${D:-480} ;;
status)
  aws cloudwatch describe-alarms --alarm-names high-cpu-property-api --query 'MetricAlarms[0].[StateValue,StateUpdatedTimestamp,StateReason]' --output text
  aws cloudwatch describe-alarm-history --alarm-name high-cpu-property-api --history-item-type StateUpdate --query 'AlarmHistoryItems[].[Timestamp,HistorySummary]' --output text ;;
down)
  aws cloudwatch delete-alarms --alarm-names high-cpu-property-api || true
  aws cloudwatch delete-dashboards --dashboard-names training-dashboard || true
  T=$(aws sns list-topics --query "Topics[?ends_with(TopicArn,':training-alerts')].TopicArn" --output text); [ -n "$T" ] && aws sns delete-topic --topic-arn $T
  cd "$ROOT/week-09" && terraform destroy ;;
*) echo "usage: $0 up|image|observe|load|status|down"; exit 1 ;;
esac
