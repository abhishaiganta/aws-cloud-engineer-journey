#!/usr/bin/env bash
# Short, camera-safe commands for the video. Nothing here prints the account ID,
# a secret value or a full listing row.
#   demo.sh url              # prints the prod URL (use: export ALB=$(demo.sh url))
#   demo.sh colors           # which color is live, healthy targets per color, versions on :80 and :8080
#   demo.sh listing R100001  # HTTP code + id, city, status only (listing data is licensed)
#   demo.sh city Fresno      # how many listings come back for a city
#   demo.sh status R100001   # just the HTTP code
#   demo.sh secrets          # task definition env vs secrets + the execution role policy, account masked
#   demo.sh plan             # terraform plan in infra/ with the video build flags, result line only
set -euo pipefail
source "$(dirname "$0")/lib.sh"
mask() { sed -E 's/[0-9]{12}/<acct>/g; s/\.c[a-z0-9]{11}\.us-east-1/.<id>.us-east-1/g; s/(rds!db-)[A-Za-z0-9-]+/\1<id>/g'; }
cmd=${1:-}; arg=${2:-}

case "$cmd" in
  url) discover; echo "http://$ALB_DNS" ;;
  colors)
    discover
    echo "live (port 80):  $LIVE   healthy targets: $(healthy_count $LIVE_TG)"
    echo "idle (port 8080): $IDLE   healthy targets: $(healthy_count $IDLE_TG)"
    echo "prod :80   /health -> $(curl -s -m 5 http://$ALB_DNS/health)"
    echo "test :8080 /health -> $(curl -s -m 5 http://$ALB_DNS:8080/health)" ;;
  listing)
    discover
    curl -s -m 5 -w '\n%{http_code}' "http://$ALB_DNS/properties/${arg:-R100001}" | python3 -c '
import sys, json
*body, code = sys.stdin.read().split("\n")
print("HTTP", code)
d = json.loads("\n".join(body) or "{}")
keys = ("L_ListingID", "L_City", "L_Status")
print(json.dumps({k: d[k] for k in keys if k in d} or d, indent=2))
if "L_ListingID" in d: print("fields returned:", ", ".join(d))' ;;
  city)
    discover
    n=$(curl -s -m 5 "http://$ALB_DNS/properties?city=${arg:-Fresno}" | python3 -c 'import sys,json; print(len(json.load(sys.stdin)))')
    echo "${arg:-Fresno}: $n listings returned (the API caps a page at 50)" ;;
  status)
    discover
    curl -s -m 5 -o /dev/null -w "GET /properties/${arg:-R100001} -> HTTP %{http_code}\n" "http://$ALB_DNS/properties/${arg:-R100001}" ;;
  secrets)
    echo "== task definition property-api (latest): plain env vs secrets =="
    aws ecs describe-task-definition --task-definition property-api \
      --query 'taskDefinition.{revision:revision,environment:containerDefinitions[0].environment[].name,secrets:containerDefinitions[0].secrets}' | mask
    echo; echo "== execution role propertylite-ecs-execution, inline policy read-db-secret =="
    aws iam get-role-policy --role-name propertylite-ecs-execution --policy-name read-db-secret --query PolicyDocument | mask ;;
  plan)
    cd "$HERE/../infra" && terraform plan -input=false -no-color -var db_snapshot_identifier=propertylite-seed -var enable_bastion=${BASTION:-true} 2>&1 | mask | grep -E "^(No changes|Your infrastructure|Plan:|Error)" ;;
  *) sed -n '2,10p' "$0"; exit 1 ;;
esac
