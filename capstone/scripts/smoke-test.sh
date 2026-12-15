#!/usr/bin/env bash
# Smoke test a PropertyLite endpoint. Used by the pipeline (against :8080 before
# cutover and :80 after) and by me by hand.
#   smoke-test.sh <base-url> [expected-commit-prefix] [attempts]
# Passes only if, in one round:
#   /health  -> 200, status ok (and commit matches if given)
#   /ready   -> 200 (DB reachable)
#   /properties/R100001 -> 200 with that listing id
#   /properties?city=Sacramento -> 200 and a JSON list
set -uo pipefail
BASE=${1:?usage: smoke-test.sh <base-url> [commit] [attempts]}
WANT_COMMIT=${2:-}
ATTEMPTS=${3:-20}
WANT_COMMIT=${WANT_COMMIT:0:7}

get() { curl -s --max-time 5 -o /tmp/smoke.$$ -w '%{http_code}' "$1"; }

for i in $(seq 1 "$ATTEMPTS"); do
  ok=1; why=""
  c=$(get "$BASE/health"); h=$(cat /tmp/smoke.$$ 2>/dev/null)
  if [ "$c" != 200 ]; then ok=0; why="/health $c"
  elif [ -n "$WANT_COMMIT" ] && ! grep -q "\"commit\":\"$WANT_COMMIT\"" <<<"$h"; then ok=0; why="/health answered by another build: $h"
  fi
  if [ $ok = 1 ]; then c=$(get "$BASE/ready"); [ "$c" = 200 ] || { ok=0; why="/ready $c"; }; fi
  if [ $ok = 1 ]; then
    c=$(get "$BASE/properties/R100001")
    if [ "$c" != 200 ] || ! grep -q '"L_ListingID":"R100001"' /tmp/smoke.$$; then ok=0; why="/properties/R100001 $c"; fi
  fi
  if [ $ok = 1 ]; then
    c=$(get "$BASE/properties?city=Sacramento")
    if [ "$c" != 200 ] || ! head -c1 /tmp/smoke.$$ | grep -q '\['; then ok=0; why="/properties?city= $c"; fi
  fi
  if [ $ok = 1 ]; then
    echo "SMOKE PASS $BASE (attempt $i): $h"
    rm -f /tmp/smoke.$$; exit 0
  fi
  echo "attempt $i/$ATTEMPTS failed: $why"
  sleep 6
done
rm -f /tmp/smoke.$$
echo "SMOKE FAIL $BASE"
exit 1
