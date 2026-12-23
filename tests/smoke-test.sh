#!/bin/bash
# End-to-end smoke test executed ON an EC2 instance via SSM Run Command.
# Usage: bash smoke-test.sh [alb-dns-name]   (optional: cross-instance session test via ALB)
# Verifies: health, login, CRUD, S3 image upload/download, DB sessions,
# and session persistence across two EC2 instances.
set -euo pipefail

PEER_IP="${1:-}"
BASE="http://127.0.0.1"
COOKIE="/tmp/php-app-smoke-cookies.txt"
PNG="/tmp/php-app-smoke.png"
EMAIL="smoke-$(date +%s)@example.com"
FAILURES=0

pass() { echo "[PASS] $1"; }
fail() { echo "[FAIL] $1"; FAILURES=$((FAILURES + 1)); }
assert() { if [ "$1" = "1" ]; then pass "$2"; else fail "$2"; fi; }

cleanup() {
  rm -f "$COOKIE" "$PNG" /tmp/php-app-smoke-fetched.png
}
trap cleanup EXIT

# Read runtime settings via PHP (never echo the DB password)
cat > /tmp/php-app-env.php <<'PHPEOF'
<?php
$c = require '/etc/php-app/config.php';
foreach (['db_host','db_port','db_name','db_user','db_password','s3_bucket','region','admin_password'] as $k) {
    echo 'APP_' . strtoupper($k) . '=' . escapeshellarg((string) $c[$k]) . "\n";
}
PHPEOF
eval "$(php /tmp/php-app-env.php)"
export MYSQL_PWD="$APP_DB_PASSWORD"
db_query() {
  mysql -N -B -h "$APP_DB_HOST" -P "$APP_DB_PORT" -u "$APP_DB_USER" "$APP_DB_NAME" -e "$1"
}

# 1. Health endpoint
HEALTH="$(curl -s --max-time 30 -w '\n%{http_code}' "$BASE/health.php")"
CODE="$(echo "$HEALTH" | tail -n1)"
assert "$([ "$CODE" = "200" ] && echo 1 || echo 0)" "health.php returns HTTP 200"
assert "$(echo "$HEALTH" | grep -q '"status":"ok"' && echo 1 || echo 0)" "health.php reports DB ok"

# 2. Login page + CSRF token
PAGE="$(curl -s --max-time 30 -c "$COOKIE" "$BASE/")"
TOKEN="$(echo "$PAGE" | grep -o 'name="csrf_token" value="[^"]*"' | head -n1 | sed 's/.*value="\([^"]*\)".*/\1/')"
assert "$([ -n "$TOKEN" ] && echo 1 || echo 0)" "CSRF token present on login page"

LOGIN="$(curl -s --max-time 30 -b "$COOKIE" -c "$COOKIE" -X POST \
  --data-urlencode "csrf_token=$TOKEN" \
  --data-urlencode "action=login" \
  --data-urlencode "username=admin" \
  --data-urlencode "password=$APP_ADMIN_PASSWORD" "$BASE/")"
assert "$(echo "$LOGIN" | grep -q 'Students (' && echo 1 || echo 0)" "Login succeeded and session established"

# 3. Create student with a real PNG image
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==' | base64 -d > "$PNG"
CREATE="$(curl -s --max-time 30 -b "$COOKIE" -c "$COOKIE" -X POST \
  -F "csrf_token=$TOKEN" -F "action=save" -F "id=0" \
  -F "name=Smoke Test Student" -F "email=$EMAIL" -F "course=Computer Science" -F "age=22" \
  -F "image=@$PNG;type=image/png" "$BASE/")"
assert "$(echo "$CREATE" | grep -q 'Smoke Test Student' && echo 1 || echo 0)" "Student created via CRUD form"

# 4. DB row + S3 object
KEY="$(db_query "SELECT image_key FROM students WHERE email='$EMAIL';" | tr -d '\r')"
assert "$([[ "$KEY" == uploads/*.png ]] && echo 1 || echo 0)" "Image key stored in students table: $KEY"

if aws s3api head-object --bucket "$APP_S3_BUCKET" --key "$KEY" --region "$APP_REGION" >/dev/null 2>&1; then
  assert 1 "Image uploaded to private S3 bucket via IAM role"
else
  assert 0 "Image uploaded to private S3 bucket via IAM role"
fi

IMG="$(curl -s --max-time 30 -o /tmp/php-app-smoke-fetched.png -w '%{http_code} %{content_type}' "$BASE/image.php?key=$KEY")"
assert "$([[ "$IMG" == "200 image/png" ]] && echo 1 || echo 0)" "image.php serves image from S3 (200 image/png)"

# 5. PHP session row in shared DB
SID="$(grep -i phpsessid "$COOKIE" | awk '{print $NF}' | tr -d '\r')"
SESSIONS="$(db_query "SELECT COUNT(*) FROM sessions WHERE id='$SID';" | tr -d '\r')"
assert "$([ "$SESSIONS" = "1" ] && echo 1 || echo 0)" "PHP session persisted in MySQL sessions table"

# 6. Session persistence across instances (same cookie sent to peer instance)
if [ -n "$PEER_IP" ]; then
  PEER_PAGE="$(curl -s --max-time 30 -b "$COOKIE" "http://$PEER_IP/")"
  assert "$(echo "$PEER_PAGE" | grep -q 'Signed in as' && echo 1 || echo 0)" "Session survives ALB-style routing to peer instance $PEER_IP"
  PEER_HEALTH="$(curl -s --max-time 30 "http://$PEER_IP/health.php")"
  LOCAL_ID="$(echo "$HEALTH" | head -n1 | grep -o '"instance_id":"[^"]*"')"
  PEER_ID="$(echo "$PEER_HEALTH" | grep -o '"instance_id":"[^"]*"')"
  assert "$([ "$LOCAL_ID" != "$PEER_ID" ] && echo 1 || echo 0)" "Two distinct EC2 instances verified ($LOCAL_ID vs $PEER_ID)"
fi

# 7. Delete the test student (CRUD delete + S3 cleanup)
curl -s --max-time 30 -b "$COOKIE" -X POST \
  --data-urlencode "csrf_token=$TOKEN" \
  --data-urlencode "action=delete" \
  --data-urlencode "id=$(db_query "SELECT id FROM students WHERE email='$EMAIL';" | tr -d '\r')" \
  "$BASE/" >/dev/null
REMAINING="$(db_query "SELECT COUNT(*) FROM students WHERE email='$EMAIL';" | tr -d '\r')"
assert "$([ "$REMAINING" = "0" ] && echo 1 || echo 0)" "Student deleted via CRUD"

echo ""
if [ "$FAILURES" -eq 0 ]; then echo "ALL SMOKE TESTS PASSED"; exit 0; fi
echo "$FAILURES SMOKE TEST(S) FAILED"; exit 1
