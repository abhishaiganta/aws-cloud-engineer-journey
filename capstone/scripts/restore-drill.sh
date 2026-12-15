#!/usr/bin/env bash
# Backup & restore drill (depth item 3). Every step is timestamped into
# docs/evidence/restore-drill-<time>.log.
#
#   restore-drill.sh                 # snapshot path (default)
#   MODE=pitr restore-drill.sh       # point-in-time restore instead of a snapshot
#   ROW=R100001 restore-drill.sh     # which listing to "lose"
#
# Flow: snapshot -> delete a known row -> API 404 -> restore to a NEW instance
# -> verify the row is there -> copy it back into prod -> API 200 -> delete the
# restored instance (and the drill snapshot).
# Needs the bastion: terraform apply -var enable_bastion=true
set -euo pipefail
source "$(dirname "$0")/lib.sh"
MODE=${MODE:-snapshot}
ROW=${ROW:-R100001}
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOGFILE="$EVIDENCE_DIR/restore-drill-$MODE-$STAMP.log"
SNAP=propertylite-drill-$STAMP
RESTORED=propertylite-db-restored
discover
API="http://$ALB_DNS/properties/$ROW"
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$API"; }

log "=== restore drill ($MODE), row $ROW, prod $DB_ID ==="
# Listing values are licensed data, so the log never shows them: a checksum of
# the row's API columns proves the restored row is identical to the original.
ROWSUM="SELECT L_ListingID, MD5(CONCAT_WS('|', L_City, L_Keyword2, LM_Dec_3, LM_Int2_3, L_SystemPrice, L_Status)) AS row_checksum FROM rets_property WHERE L_ListingID='$ROW'"
log "T0 API before: HTTP $(code)"
"$HERE/db.sh" "$ROWSUM" | tee -a "$LOGFILE"
"$HERE/db.sh" "SELECT COUNT(*) AS total_rows FROM rets_property" | tee -a "$LOGFILE"

if [ "$MODE" = snapshot ]; then
  S0=$(epoch)
  aws rds create-db-snapshot --db-instance-identifier $DB_ID --db-snapshot-identifier $SNAP >/dev/null
  log "T1 snapshot $SNAP started"
  aws rds wait db-snapshot-available --db-snapshot-identifier $SNAP
  log "T2 snapshot available after $(( $(epoch) - S0 ))s"
fi

# The incident: a row disappears.
sleep 2
DELETE_AT=$(ts)
"$HERE/db.sh" "DELETE FROM rets_property WHERE L_ListingID='$ROW'; SELECT ROW_COUNT() AS deleted" | tee -a "$LOGFILE"
log "T3 INCIDENT: deleted $ROW at $DELETE_AT"
sleep 2
log "T4 API after delete: HTTP $(code) (expect 404)"

SUBNETS=$(aws rds describe-db-instances --db-instance-identifier $DB_ID --query 'DBInstances[0].DBSubnetGroup.DBSubnetGroupName' --output text)
SG=$(aws rds describe-db-instances --db-instance-identifier $DB_ID --query 'DBInstances[0].VpcSecurityGroups[0].VpcSecurityGroupId' --output text)
CLASS=$(aws rds describe-db-instances --db-instance-identifier $DB_ID --query 'DBInstances[0].DBInstanceClass' --output text)
R0=$(epoch)
if [ "$MODE" = snapshot ]; then
  aws rds restore-db-instance-from-db-snapshot --db-instance-identifier $RESTORED \
    --db-snapshot-identifier $SNAP --db-instance-class $CLASS --db-subnet-group-name $SUBNETS \
    --vpc-security-group-ids $SG --no-publicly-accessible --no-multi-az \
    --backup-retention-period 0 --tags Key=Project,Value=propertylite-capstone Key=Purpose,Value=restore-drill >/dev/null
else
  # Restore to 1 second before the delete. PITR can only go up to
  # LatestRestorableTime (~5 min behind), so wait for it to pass the target.
  TARGET=$(date -u -d "$DELETE_AT - 1 second" +%Y-%m-%dT%H:%M:%SZ)
  log "PITR target $TARGET; waiting for LatestRestorableTime to pass it"
  while :; do
    LRT=$(aws rds describe-db-instances --db-instance-identifier $DB_ID --query 'DBInstances[0].LatestRestorableTime' --output text)
    [ "$(date -u -d "$LRT" +%s)" -gt "$(date -u -d "$TARGET" +%s)" ] && break
    sleep 20
  done
  log "LatestRestorableTime $LRT (waited $(( $(epoch) - R0 ))s)"
  aws rds restore-db-instance-to-point-in-time --source-db-instance-identifier $DB_ID \
    --target-db-instance-identifier $RESTORED --restore-time $TARGET --db-instance-class $CLASS \
    --db-subnet-group-name $SUBNETS --vpc-security-group-ids $SG --no-publicly-accessible --no-multi-az \
    --backup-retention-period 0 --tags Key=Project,Value=propertylite-capstone Key=Purpose,Value=restore-drill >/dev/null
fi
log "T5 restore of $RESTORED started"
aws rds wait db-instance-available --db-instance-identifier $RESTORED
log "T6 restored instance available after $(( $(epoch) - R0 ))s"

log "T7 row on the restored copy:"
DB_TARGET=$RESTORED "$HERE/db.sh" "$ROWSUM" | tee -a "$LOGFILE"

# Recovery: copy just that row back into prod (surgical; the alternative,
# repointing DB_HOST at the restored instance, would lose every write made
# after the snapshot).
RESTORED_HOST=$(db_endpoint $RESTORED)
cat > /tmp/pl-copy.$$ <<REMOTE
mysqldump --ssl -h '$RESTORED_HOST' -u "\$DBUSER" --no-create-info --skip-triggers --compact \
  --where="L_ListingID='$ROW'" training_data rets_property > /tmp/row.sql
wc -c < /tmp/row.sql
M < /tmp/row.sql
rm -f /tmp/row.sql
M -t -e "$ROWSUM"
REMOTE
"$HERE/db.sh" --script /tmp/pl-copy.$$ | tee -a "$LOGFILE"
rm -f /tmp/pl-copy.$$
log "T8 row copied back into prod"
sleep 2
log "T9 API after recovery: HTTP $(code) (expect 200)"
log "RECOVERY TIME (incident -> API 200): $(( $(epoch) - $(date -u -d "$DELETE_AT" +%s) ))s"

if [ "${KEEP_RESTORED:-no}" != yes ]; then
  aws rds delete-db-instance --db-instance-identifier $RESTORED --skip-final-snapshot --delete-automated-backups >/dev/null
  log "deleting $RESTORED (no final snapshot, no retained backups)"
  [ "$MODE" = snapshot ] && aws rds delete-db-snapshot --db-snapshot-identifier $SNAP >/dev/null && log "deleted drill snapshot $SNAP"
  aws rds wait db-instance-deleted --db-instance-identifier $RESTORED
  log "restored instance gone"
fi
log "=== drill complete. Log: $LOGFILE ==="
