#!/usr/bin/env bash
# Manual rollback: point prod :80 back at the other (standby) color.
# Checks the standby actually has healthy targets and passes a smoke test
# through :8080 first, so a rollback can't make things worse.
#   rollback.sh            # asks before flipping
#   rollback.sh --yes      # no prompt (for drills)
set -euo pipefail
source "$(dirname "$0")/lib.sh"
LOGFILE="$EVIDENCE_DIR/rollback-$(date -u +%Y%m%dT%H%M%SZ).log"

discover
log "prod :80 -> $LIVE   standby -> $IDLE"
n=$(healthy_count "$IDLE_TG")
[ "$n" -ge 1 ] || die "standby pl-$IDLE has 0 healthy targets; nothing safe to roll back to"

# Make sure :8080 is on the standby, then smoke it (no commit pin: any good build).
aws elbv2 modify-listener --listener-arn $TEST_LISTENER --default-actions Type=forward,TargetGroupArn=$IDLE_TG >/dev/null
"$HERE/smoke-test.sh" "http://$ALB_DNS:8080" "" 5 | tee -a "$LOGFILE" || die "standby failed smoke test; not rolling back"

if [ "${1:-}" != "--yes" ]; then
  read -r -p "Flip prod :80 from $LIVE to $IDLE? [y/N] " a; [ "$a" = y ] || die "aborted"
fi

T0=$(epoch)
aws elbv2 modify-listener --listener-arn $PROD_LISTENER --default-actions Type=forward,TargetGroupArn=$IDLE_TG >/dev/null
aws elbv2 modify-listener --listener-arn $TEST_LISTENER --default-actions Type=forward,TargetGroupArn=$LIVE_TG >/dev/null
log "ROLLBACK: prod :80 now -> $IDLE (listener change took $(( $(epoch) - T0 ))s)"

# Standby was 1 task; give the new live color full capacity.
aws ecs update-service --cluster $CLUSTER --service $IDLE_SVC --desired-count 2 >/dev/null
log "scaled $IDLE_SVC to 2"
"$HERE/smoke-test.sh" "http://$ALB_DNS" "" 5 | tee -a "$LOGFILE"
log "done. Log: $LOGFILE"
