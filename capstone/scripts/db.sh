#!/usr/bin/env bash
# Run SQL against an RDS instance from the SSM bastion, without SSH and
# without the Session Manager plugin (uses SSM Run Command).
#   db.sh "SELECT COUNT(*) FROM rets_property"            # prod DB
#   DB_TARGET=propertylite-db-restored db.sh "SELECT ..."  # another instance
#   db.sh --script file.sh                                  # run a bash script on the bastion
# The password is fetched ON the bastion from Secrets Manager and passed to the
# mysql client via MYSQL_PWD, so it never appears in this terminal, in the SSM
# command document or in CloudTrail.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
TARGET=${DB_TARGET:-$DB_ID}
TIMEOUT=${DB_TIMEOUT:-600}

IID=$(bastion_id)
[ "$IID" != None ] && [ -n "$IID" ] || die "no running bastion (terraform apply -var enable_bastion=true)"
HOST=$(db_endpoint "$TARGET")
SECRET=$(db_secret_arn "$TARGET")
[ "$SECRET" != None ] || SECRET=$(db_secret_arn "$DB_ID")  # restored copies share the source password

PRELUDE="set -euo pipefail
export AWS_DEFAULT_REGION=$AWS_REGION
export MYSQL_PWD=\$(aws secretsmanager get-secret-value --secret-id '$SECRET' --query SecretString --output text | jq -r .password)
DBUSER=\$(aws secretsmanager get-secret-value --secret-id '$SECRET' --query SecretString --output text | jq -r .username)
DBHOST='$HOST'
M() { mysql --ssl -h \"\$DBHOST\" -u \"\$DBUSER\" training_data \"\$@\"; }"

if [ "${1:-}" = "--script" ]; then
  BODY=$(cat "$2")
else
  SQL=${1:?usage: db.sh \"SQL\" | db.sh --script file}
  BODY="M -t -e $(printf '%q' "$SQL")"
fi

PARAMS=$(python3 -c 'import json,sys; print(json.dumps({"commands": [sys.argv[1]], "executionTimeout": [sys.argv[2]]}))' "$PRELUDE
$BODY" "$TIMEOUT")
CID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --comment "propertylite db.sh" --parameters "$PARAMS" --query Command.CommandId --output text)

while :; do
  sleep 3
  ST=$(aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query Status --output text 2>/dev/null || echo Pending)
  case $ST in Pending|InProgress|Delayed) continue ;; esac
  break
done
aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query StandardOutputContent --output text
ERR=$(aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query StandardErrorContent --output text)
[ -n "$ERR" ] && [ "$ERR" != None ] && echo "$ERR" | grep -v "Using a password" >&2 || true
[ "$ST" = Success ] || die "command $CID finished with $ST"
