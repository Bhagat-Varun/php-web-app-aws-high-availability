#!/bin/bash
# EC2 user data for Amazon Linux 2023 (Apache + PHP 8 + PHP student app).
# Rendered by scripts/render-user-data.ps1 from this template.
# No access keys: everything comes from the EC2 IAM Instance Profile.
set -euo pipefail
exec > >(tee -a /var/log/php-app-user-data.log) 2>&1

REGION="{{REGION}}"
BUCKET="{{BUCKET}}"
PARAM_PREFIX="{{PARAM_PREFIX}}"

echo "=== Bootstrap started $(date -u) ==="

# 1. Install Apache, PHP 8, MySQL driver, AWS CLI v2 and mysql client
dnf update -y
dnf install -y httpd php8.3 php8.3-cli php8.3-common php8.3-mysqlnd php8.3-mbstring php8.3-xml php8.3-modphp mariadb105
if ! command -v aws >/dev/null 2>&1; then
  dnf install -y awscli
fi
mkdir -p /var/log/php-app /etc/php-app
chown apache:apache /var/log/php-app

# 2. Ensure Apache loads the PHP module (AL2023 normally does this automatically)
if ! grep -rql 'php_module' /etc/httpd/conf.modules.d/ 2>/dev/null; then
  echo 'LoadModule php_module /usr/lib64/httpd/modules/libphp.so' > /etc/httpd/conf.modules.d/99-php.conf
fi
cat > /etc/httpd/conf.d/php-app.conf <<'EOF'
<FilesMatch \.php$>
    SetHandler application/x-httpd-php
</FilesMatch>
DirectoryIndex index.php index.html
EOF

cat > /etc/php.d/99-php-app.ini <<'EOF'
upload_max_filesize = 5M
post_max_size = 6M
expose_php = Off
log_errors = On
error_log = /var/log/php-app/php-error.log
EOF

# 3. Fetch configuration and secrets from SSM Parameter Store (IAM role only)
get_param() {
  local name="$1" decrypt="$2" args val i
  args=(ssm get-parameter --name "$name" --region "$REGION" --query 'Parameter.Value' --output text)
  if [ "$decrypt" = "true" ]; then args+=(--with-decryption); fi
  for i in $(seq 1 15); do
    if val="$(aws "${args[@]}" 2>/dev/null)"; then
      printf '%s' "$val"
      return 0
    fi
    sleep 4
  done
  echo "ERROR: unable to read SSM parameter $name" >&2
  return 1
}

DB_HOST="$(get_param "${PARAM_PREFIX}/db/host" false)"
DB_PORT="$(get_param "${PARAM_PREFIX}/db/port" false)"
DB_NAME="$(get_param "${PARAM_PREFIX}/db/name" false)"
DB_USER="$(get_param "${PARAM_PREFIX}/db/user" false)"
DB_PASS="$(get_param "${PARAM_PREFIX}/db/password" true)"
APP_BUCKET="$(get_param "${PARAM_PREFIX}/s3/bucket" false)"
ADMIN_PASS="$(get_param "${PARAM_PREFIX}/app/admin-password" false)"

cat > /etc/php-app/config.php <<EOF
<?php
return [
    'db_host'        => '${DB_HOST}',
    'db_port'        => ${DB_PORT},
    'db_name'        => '${DB_NAME}',
    'db_user'        => '${DB_USER}',
    'db_password'    => '${DB_PASS}',
    's3_bucket'      => '${APP_BUCKET}',
    'region'         => '${REGION}',
    'admin_password' => '${ADMIN_PASS}',
];
EOF
chown root:apache /etc/php-app/config.php
chmod 0640 /etc/php-app/config.php

# 4. Download the application bundle and SQL schema from the private S3 bucket
rm -f /var/www/html/index.html
aws s3 cp "s3://${APP_BUCKET}/app/" /var/www/html/ --recursive --region "$REGION"
aws s3 cp "s3://${APP_BUCKET}/db/schema.sql" /tmp/schema.sql --region "$REGION"
chown -R apache:apache /var/www/html
find /var/www/html -type d -exec chmod 0755 {} +
find /var/www/html -type f -exec chmod 0644 {} +

# 5. Apply the idempotent schema (students + shared sessions)
for i in $(seq 1 15); do
  if MYSQL_PWD="$DB_PASS" mysql -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" "$DB_NAME" < /tmp/schema.sql; then
    break
  fi
  echo "Waiting for RDS to accept connections ($i/15)..."
  sleep 5
done
rm -f /tmp/schema.sql

# 6. Start Apache
systemctl enable --now httpd
systemctl restart httpd
echo "=== Bootstrap complete $(date -u) ==="
