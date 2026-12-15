#!/usr/bin/env bash
# What happens if tasks are NOT restarted after a rotation? Rotate, then drop
# the app's DB connections from the server side (what an idle timeout, a DB
# reboot or a network blip would do). Old tasks reconnect with the stale
# password and fail. Recovery: force a new deployment.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOGFILE="$EVIDENCE_DIR/rotate-secret-stale-$STAMP.log"
discover
SECRET=$(db_secret_arn)
cur() { aws secretsmanager describe-secret --secret-id "$SECRET" --query 'VersionIdsToStages' --output json | python3 -c 'import json,sys; d=json.load(sys.stdin); print([k for k,v in d.items() if "AWSCURRENT" in v][0])'; }
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://$ALB_DNS/$1"; }

python3 "$HERE/probe.py" "http://$ALB_DNS/properties/R100001" --rate 5 --duration 0 --quiet \
  --out "$EVIDENCE_DIR/rotate-stale-$STAMP.csv" > "$EVIDENCE_DIR/rotate-stale-probe-$STAMP.txt" 2>&1 &
PROBE=$!
trap 'kill -INT $PROBE 2>/dev/null || true' EXIT
sleep 10

B=$(cur)
aws secretsmanager rotate-secret --secret-id "$SECRET" >/dev/null
log "rotation requested; tasks will NOT be restarted"
until [ "$(cur)" != "$B" ]; do sleep 5; done
log "rotated"
sleep 5
cat > /tmp/pl-kill.$$ <<'REMOTE'
for id in $(M -N -e "SELECT id FROM information_schema.processlist WHERE user='admin' AND id<>CONNECTION_ID() AND command NOT IN ('Daemon','Binlog Dump')"); do M -e "CALL mysql.rds_kill($id)" || true; done
echo "app connections left: $(M -N -e "SELECT COUNT(*)-1 FROM information_schema.processlist WHERE user='admin'")"
REMOTE
"$HERE/db.sh" --script /tmp/pl-kill.$$ | tee -a "$LOGFILE"; rm -f /tmp/pl-kill.$$
log "killed the app's DB connections (simulated idle timeout / failover)"
sleep 20
log "API with stale password: /ready $(code ready)  /properties/R100001 $(code properties/R100001)  /health $(code health)"

T1=$(epoch)
aws ecs update-service --cluster $CLUSTER --service $LIVE_SVC --force-new-deployment >/dev/null
log "recovery: force-new-deployment $LIVE_SVC"
aws ecs wait services-stable --cluster $CLUSTER --services $LIVE_SVC
log "stable after $(( $(epoch) - T1 ))s; API: /properties/R100001 $(code properties/R100001)"
aws ecs update-service --cluster $CLUSTER --service $IDLE_SVC --force-new-deployment >/dev/null
sleep 10
kill -INT $PROBE; wait $PROBE 2>/dev/null || true; trap - EXIT
tail -9 "$EVIDENCE_DIR/rotate-stale-probe-$STAMP.txt" | tee -a "$LOGFILE"
