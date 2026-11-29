#!/usr/bin/env bash
# CareerPilot AI - post-deploy checks (run as root on the VM by the auto-launch workflow).
# Checks: HTTPS, sign-in required, sign-in works, a test record survives an app restart, backup runs.
set -uo pipefail
APP=/opt/careerpilot
HOST=$(cat /etc/careerpilot.host)
BASE="https://$HOST"
val() { grep "^$1=" "$APP/.env" | head -1 | cut -d= -f2- | sed -e "s/^'//" -e "s/'$//"; }
U=$(val BASIC_AUTH_USER); P=$(val BASIC_AUTH_PASSWORD)
pass=0; fail=0
ok()  { echo "VERIFY PASS: $*"; pass=$((pass+1)); }
bad() { echo "VERIFY FAIL: $*"; fail=$((fail+1)); }

login() {
  curl -sS -X POST "$BASE/api/auth/login" -H 'Content-Type: application/json' \
    -d "$(jq -n --arg u "$U" --arg p "$P" '{username:$u,password:$p}')" | jq -r '.data.token // empty'
}

# 1. HTTPS certificate (Let's Encrypt can take a minute)
for i in $(seq 1 30); do curl -fsS "$BASE/health" >/dev/null 2>&1 && break; sleep 10; done
if curl -fsS "$BASE/health" >/dev/null 2>&1; then ok "HTTPS live at $BASE (valid certificate)"; else bad "HTTPS not reachable at $BASE"; fi

# 2. API refuses anonymous access
code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/jobs")
if [ "$code" = 401 ] || [ "$code" = 403 ]; then ok "anonymous API request blocked (HTTP $code)"; else bad "anonymous API request returned HTTP $code"; fi

# 3. Sign-in works
TOKEN=$(login)
if [ -n "$TOKEN" ]; then ok "sign-in as '$U' returned a session token"; else bad "sign-in failed"; fi

# 4. Test record survives an app restart
ID=$(curl -sS -X POST "$BASE/api/manual-jobs/import" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d "$(jq -n --arg s "deploy-check-$(date -u +%s)" '{skipTailoring:true, job:{source:"manual", sourceJobId:$s, title:"CareerPilot deploy check", employer:"Persistence test", jobUrl:"https://example.com/careerpilot-deploy-check", jobDescription:"Test record created automatically to confirm data survives an app restart. Safe to delete."}}')" \
  | jq -r '.data.id // empty')
if [ -n "$ID" ]; then ok "test record created (id $ID)"; else bad "could not create test record"; fi
cd "$APP" && docker compose -f compose.oracle.yml restart >/dev/null 2>&1
for i in $(seq 1 30); do curl -fsS http://127.0.0.1:3005/health >/dev/null 2>&1 && break; sleep 5; done
TOKEN=$(login)
title=$(curl -sS "$BASE/api/jobs/$ID" -H "Authorization: Bearer $TOKEN" | jq -r '.data.title // empty')
if [ -n "$ID" ] && [ "$title" = "CareerPilot deploy check" ]; then ok "test record still there after app restart"; else bad "test record missing after restart"; fi

# 5. Backup runs (local + Object Storage)
if /usr/local/bin/careerpilot-backup; then ok "backup created and uploaded"; else bad "backup script failed"; fi

echo "VERIFY SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
