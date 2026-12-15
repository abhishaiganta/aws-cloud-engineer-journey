#!/usr/bin/env bash
# Copy one listing from a restored instance back into prod (the recovery step of
# the restore drill, on its own, for the video).
#   copy-row-back.sh R100001 [restored-instance-id]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
ROW=${1:?usage: copy-row-back.sh <listing-id> [restored-instance]}
RESTORED=${2:-propertylite-db-restored}
RESTORED_HOST=$(db_endpoint "$RESTORED")
cat > /tmp/pl-copy.$$ <<REMOTE
mysqldump --ssl -h '$RESTORED_HOST' -u "\$DBUSER" --no-create-info --skip-triggers --compact \
  --where="L_ListingID='$ROW'" training_data rets_property > /tmp/row.sql
echo "rows in dump: \$(grep -c '^INSERT' /tmp/row.sql)"
M < /tmp/row.sql && rm -f /tmp/row.sql
M -t -e "SELECT L_ListingID, MD5(CONCAT_WS('|', L_City, L_Keyword2, LM_Dec_3, LM_Int2_3, L_SystemPrice, L_Status)) AS row_checksum FROM rets_property WHERE L_ListingID='$ROW'"
REMOTE
"$HERE/db.sh" --script /tmp/pl-copy.$$
rm -f /tmp/pl-copy.$$
discover
echo "API: $(curl -s -o /dev/null -w '%{http_code}' http://$ALB_DNS/properties/$ROW)"
