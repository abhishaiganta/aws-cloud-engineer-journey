#!/usr/bin/env bash
# Secrets extra: rotate the RDS-managed master password and show what the
# running app does. ECS injects DB_PASSWORD once, at task start, so:
#   * open DB connections keep working after rotation
#   * a NEW connection from an old task would use the old password and fail
#   * restarting tasks (force-new-deployment) picks up the new value
set -euo pipefail
source "$(dirname "$0")/lib.sh"
LOGFILE="$EVIDENCE_DIR/rotate-secret-$(date -u +%Y%m%dT%H%M%SZ).log"
discover
SECRET=$(db_secret_arn)
api() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://$ALB_DNS/$1"; }

BEFORE=$(aws secretsmanager describe-secret --secret-id "$SECRET" --query 'VersionIdsToStages' --output json | python3 -c 'import json,sys; d=json.load(sys.stdin); print([k for k,v in d.items() if "AWSCURRENT" in v][0])')
log "AWSCURRENT version before: $BEFORE"
log "API before: /ready $(api ready)  /properties/R100001 $(api properties/R100001)"

T0=$(epoch)
aws secretsmanager rotate-secret --secret-id "$SECRET" >/dev/null
log "rotation requested"
while :; do
  NOW=$(aws secretsmanager describe-secret --secret-id "$SECRET" --query 'VersionIdsToStages' --output json | python3 -c 'import json,sys; d=json.load(sys.stdin); print([k for k,v in d.items() if "AWSCURRENT" in v][0])')
  [ "$NOW" != "$BEFORE" ] && break; sleep 5
done
log "rotated: AWSCURRENT is now $NOW after $(( $(epoch) - T0 ))s"
sleep 10
log "API right after rotation (old tasks, cached connections): /ready $(api ready)  /properties/R100001 $(api properties/R100001)"

T1=$(epoch)
for s in $LIVE_SVC $IDLE_SVC; do aws ecs update-service --cluster $CLUSTER --service $s --force-new-deployment >/dev/null; done
log "forced new deployment of both colors so tasks re-read the secret"
aws ecs wait services-stable --cluster $CLUSTER --services $LIVE_SVC $IDLE_SVC
log "stable after $(( $(epoch) - T1 ))s"
log "API after restart (new password): /ready $(api ready)  /properties/R100001 $(api properties/R100001)"
