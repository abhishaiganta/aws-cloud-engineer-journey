#!/usr/bin/env bash
# One-time load of the sanitized rets_property dump into RDS.
# Needs: infra applied with enable_bastion=true, and ~/rets_property_clean.sql.
# The dump is licensed listing data: it sits in the PRIVATE bucket only for the
# few minutes of the import and is deleted at the end (even on failure).
set -euo pipefail
source "$(dirname "$0")/lib.sh"
LOGFILE="$EVIDENCE_DIR/load-data-$(date -u +%Y%m%dT%H%M%SZ).log"
DUMP=${DUMP:-$HOME/rets_property_clean.sql}
BUCKET=${BUCKET:-my-training-bucket-abhishaisd}
KEY=private/rets_property_clean.sql
[ -f "$DUMP" ] || die "dump not found: $DUMP"

# 1. Refuse unless Block Public Access is fully on.
BPA=$(aws s3api get-public-access-block --bucket $BUCKET --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text)
[ "$BPA" = "True	True	True	True" ] || die "Block Public Access is not fully enabled on $BUCKET"
log "BPA on for $BUCKET"

cleanup() { aws s3 rm "s3://$BUCKET/$KEY" >/dev/null 2>&1 && log "dump deleted from s3://$BUCKET/$KEY"; }
trap cleanup EXIT

T0=$(epoch)
aws s3 cp "$DUMP" "s3://$BUCKET/$KEY" --sse AES256 --only-show-errors
log "uploaded dump ($(du -h "$DUMP" | cut -f1)) in $(( $(epoch) - T0 ))s"

cat > /tmp/pl-load.$$ <<REMOTE
aws s3 cp s3://$BUCKET/$KEY /tmp/dump.sql --only-show-errors
START=\$(date +%s)
M < /tmp/dump.sql
rm -f /tmp/dump.sql
echo "import_seconds=\$(( \$(date +%s) - START ))"
# The dump already carries idx_L_City; add it only if a different dump lacks it.
if [ "\$(M -N -e "SELECT COUNT(*) FROM information_schema.statistics WHERE table_schema='training_data' AND table_name='rets_property' AND column_name='L_City'")" = 0 ]; then
  M -e "ALTER TABLE rets_property ADD INDEX idx_L_City (L_City)"; echo "added idx_L_City"
fi
M -t -e "SELECT COUNT(*) AS total_rows, SUM(L_ListingID LIKE 'R1%') AS r1_ids, MIN(L_ListingID) AS first_id, MAX(L_ListingID) AS last_id FROM rets_property"
M -t -e "SHOW INDEX FROM rets_property WHERE Key_name IN ('PRIMARY','L_ListingID','idx_L_City')"
REMOTE
T1=$(epoch)
DB_TIMEOUT=3600 "$HERE/db.sh" --script /tmp/pl-load.$$ | tee -a "$LOGFILE"
rm -f /tmp/pl-load.$$
log "import finished in $(( $(epoch) - T1 ))s total"

if [ "${SEED_SNAPSHOT:-yes}" = yes ]; then
  SNAP=propertylite-seed
  aws rds delete-db-snapshot --db-snapshot-identifier $SNAP >/dev/null 2>&1 && aws rds wait db-snapshot-deleted --db-snapshot-identifier $SNAP || true
  aws rds create-db-snapshot --db-instance-identifier $DB_ID --db-snapshot-identifier $SNAP >/dev/null
  log "creating seed snapshot $SNAP (rebuilds can restore from it)"
  aws rds wait db-snapshot-available --db-snapshot-identifier $SNAP
  log "seed snapshot ready"
fi
