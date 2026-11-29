#!/usr/bin/env bash
set -uo pipefail
file=.e2e/simlock-leases.json
if [ ! -f "$file" ]; then
  exit 0
fi
if ! ids=$(jq -r '.[] | (.id? // .) | select(type == "string" and test("^[A-Za-z0-9._:-]+$"))' "$file" 2>/dev/null); then
  echo "::warning::$file is not a JSON array of lease ids; nothing released."
  exit 0
fi
for id in $ids; do
  code=$(printf 'Authorization: Bearer %s\n' "$SIMLOCK_TOKEN" \
    | curl -sS -m 15 -o /dev/null -w '%{http_code}' -X DELETE -H @- "${SIMLOCK_URL%/}/v1/leases/$id" 2>/dev/null || echo 000)
  case "$code" in
    2??) echo "Released lease $id." ;;
    404) echo "Lease $id was already released." ;;
    *) echo "::warning::Could not release lease $id (HTTP $code); it expires at its TTL." ;;
  esac
done
