#!/usr/bin/env bash
# Export real CloudWatch graphs as PNGs without the console
# (cloudwatch get-metric-widget-image). Good backup evidence for screenshots.
#   metric-images.sh [hours-back]   -> docs/evidence/*.png
set -euo pipefail
source "$(dirname "$0")/lib.sh"
H=${1:-3}
discover
ALB_DIM=$(aws elbv2 describe-load-balancers --names $ALB_NAME --query 'LoadBalancers[0].LoadBalancerArn' --output text | sed 's#.*:loadbalancer/##')
png() { # name json
  aws cloudwatch get-metric-widget-image --metric-widget "$2" --output text --query MetricWidgetImage | base64 -d > "$EVIDENCE_DIR/$1.png"
  echo "wrote docs/evidence/$1.png"
}
png ecs-cpu "{\"title\":\"ECS CPU % (blue vs green)\",\"start\":\"-PT${H}H\",\"period\":60,\"width\":900,\"height\":350,
 \"annotations\":{\"horizontal\":[{\"label\":\"alarm 70%\",\"value\":70}]},
 \"metrics\":[[\"AWS/ECS\",\"CPUUtilization\",\"ServiceName\",\"property-api-blue\",\"ClusterName\",\"$CLUSTER\",{\"label\":\"blue\"}],
              [\"AWS/ECS\",\"CPUUtilization\",\"ServiceName\",\"property-api-green\",\"ClusterName\",\"$CLUSTER\",{\"label\":\"green\"}]]}"
png alb-requests "{\"title\":\"ALB requests and 5xx per minute\",\"start\":\"-PT${H}H\",\"period\":60,\"stat\":\"Sum\",\"width\":900,\"height\":350,
 \"metrics\":[[\"AWS/ApplicationELB\",\"RequestCount\",\"LoadBalancer\",\"$ALB_DIM\"],[\".\",\"HTTPCode_Target_5XX_Count\",\".\",\".\"],[\".\",\"HTTPCode_ELB_5XX_Count\",\".\",\".\"]]}"
png healthy-hosts "{\"title\":\"Healthy targets per color\",\"start\":\"-PT${H}H\",\"period\":60,\"stat\":\"Minimum\",\"width\":900,\"height\":350,
 \"metrics\":[[\"AWS/ApplicationELB\",\"HealthyHostCount\",\"TargetGroup\",\"$(aws elbv2 describe-target-groups --names pl-blue --query 'TargetGroups[0].TargetGroupArn' --output text | sed 's#.*:##')\",\"LoadBalancer\",\"$ALB_DIM\",{\"label\":\"blue\"}],
              [\"AWS/ApplicationELB\",\"HealthyHostCount\",\"TargetGroup\",\"$(aws elbv2 describe-target-groups --names pl-green --query 'TargetGroups[0].TargetGroupArn' --output text | sed 's#.*:##')\",\"LoadBalancer\",\"$ALB_DIM\",{\"label\":\"green\"}]]}"
png rds "{\"title\":\"RDS CPU % and connections\",\"start\":\"-PT${H}H\",\"period\":60,\"width\":900,\"height\":350,
 \"metrics\":[[\"AWS/RDS\",\"CPUUtilization\",\"DBInstanceIdentifier\",\"$DB_ID\"],[\".\",\"DatabaseConnections\",\".\",\".\",{\"yAxis\":\"right\"}]]}"
png alarm-high-cpu "{\"title\":\"high-cpu-property-api\",\"start\":\"-PT${H}H\",\"width\":900,\"height\":350,
 \"annotations\":{\"alarms\":[\"arn:aws:cloudwatch:$AWS_REGION:$(aws sts get-caller-identity --query Account --output text):alarm:high-cpu-property-api\"]}}"
