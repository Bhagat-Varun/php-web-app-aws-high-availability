# Phase 3 — Console Setup: App Bundle, Launch Template, User Data & Auto Scaling Group

**Prerequisites:** Phases 1 and 2. **Region:** `ap-south-1`
**Estimated time:** 25–40 minutes
**Cost:** 2 × `t3.micro` ≈ $0.0208/hr × 2 ≈ $30/month (8 GiB gp3 each included)

---

## Step 1 — Add the demo app login parameter to SSM

**Systems Manager → Parameter Store → Create parameter:**

| Name | Tier | Type | Value |
| --- | --- | --- | --- |
| `/php-student-app/app/admin-password` | Standard | String | `Student@123` (change for a real deployment) |

The app has one demo user `admin`; its password comes from here — never from PHP source code.

---

## Step 2 — Grant the IAM role read access to `app/*`

The EC2 role downloads the PHP bundle from the private S3 bucket at boot.

1. **IAM → Roles → `php-app-ec2-role` → Permissions → `php-app-least-privilege` → Edit policy** (keep JSON editor) and add these two statements:

```json
    {
      "Sid": "ReadAppBundle",
      "Effect": "Allow",
      "Action": ["s3:GetObject"],
      "Resource": [
        "arn:aws:s3:::<YOUR-BUCKET-NAME>/app/*",
        "arn:aws:s3:::<YOUR-BUCKET-NAME>/scripts/*",
        "arn:aws:s3:::<YOUR-BUCKET-NAME>/db/*"
      ]
    },
    {
      "Sid": "ListStudentBucket",
      "Effect": "Allow",
      "Action": ["s3:ListBucket"],
      "Resource": "arn:aws:s3:::<YOUR-BUCKET-NAME>",
      "Condition": { "StringLike": { "s3:prefix": ["uploads/*", "app/*", "scripts/*", "db/*"] } }
    }
```

*(Replace the earlier single `ListStudentBucket` statement with the two above; the template `infra/phase2-data-iam.yaml` already includes them.)*

---

## Step 3 — Upload the PHP application & schema to S3

From your local machine (AWS CLI configured to `ap-south-1`), run:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\upload-app.ps1 -Bucket "<YOUR-BUCKET-NAME>"
```

This uploads `app/` → `s3://<bucket>/app/`, `db/schema.sql` → `s3://<bucket>/db/schema.sql`, and the rendered **`scripts/user-data.sh`** → `s3://<bucket>/scripts/user-data.sh`. It also writes local copies `scripts/user-data.sh` and `scripts/user-data.base64.txt`.

> If you only have Console access, use **S3 → Bucket → Upload** to upload the files in `app/` preserving the folder structure (`app/index.php`, `app/config.php`, `app/health.php`, `app/image.php`, `app/assets/style.css`, `app/src/*.php`), `db/schema.sql`, and the rendered `scripts/user-data.sh`. In Step 5 you can paste either the full user data script or a short bootstrap that downloads `s3://<bucket>/scripts/user-data.sh`.

---

## Step 4 — (Optional) Review what user data does

`scripts/user-data.sh.tpl` (and the rendered `scripts/user-data.sh`) performs, in order:

1. `dnf update -y`, installs `httpd`, `php` (PHP 8.x), `php-mysqlnd`, `php-curl`, `mariadb`, `awscli`.
2. Configures Apache to handle `.php` and PHP ini (`upload_max_filesize=5M`, `expose_php=Off`).
3. Reads all DB/S3/admin settings from **SSM Parameter Store** using the **EC2 IAM role** (`--with-decryption` for the DB password) and writes `/etc/php-app/config.php` (mode `0640`, `root:apache`) — no secrets in code or S3.
4. Downloads `app/` and `db/schema.sql` from the private bucket.
5. Applies `CREATE TABLE IF NOT EXISTS` for `students` and `sessions` (idempotent; safe on every new instance).
6. Enables and starts `httpd`; logs to `/var/log/php-app-user-data.log`.

---

## Step 5 — Create the Launch Template

1. **EC2 → Instances → Launch Templates → Create launch template**.
2. **Launch template name:** `php-app-lt` · **Template version description:** `AL2023 Apache PHP8 student app`
3. **Application and OS Images:** **Amazon Linux** → **Amazon Linux 2023 AMI** (x86_64, Kernel 6.x, free tier eligible).
4. **Instance type:** `t3.micro`.
5. **Key pair:** **Don't include a key pair** (use Systems Manager Session Manager to connect; no SSH keys to manage).
6. **Network settings:**
   - **Subnet:** don't specify (the ASG chooses private subnets)
   - **Firewall (security groups):** **Select an existing security group** → **`sg-app`** only
   - **Auto-assign public IP:** **Disable**
7. **Storage:** 8 GiB `gp3`, **Encrypted: Yes**, Delete on termination: Yes.
8. **Advanced details** (expand):
   - **IAM instance profile:** `php-app-instance-profile`
   - **Metadata version:** **V2 required (token required)**, HTTP put response hop limit `1`
   - **User data:** paste the contents of **`scripts/user-data.sh`** (text, *not* pre-base64 — the console encodes it for you), or paste the short bootstrap below (used by the CloudFormation template, which fetches the full script from S3):
     ```bash
     #!/bin/bash
     set -euo pipefail
     mkdir -p /var/log/php-app
     exec > >(tee -a /var/log/php-app-user-data.log) 2>&1
     command -v aws >/dev/null 2>&1 || dnf install -y awscli
     aws s3 cp "s3://<YOUR-BUCKET-NAME>/scripts/user-data.sh" /tmp/app-user-data.sh --region ap-south-1
     bash /tmp/app-user-data.sh
     ```
   - **Monitoring:** Enable detailed CloudWatch monitoring (optional, small cost; useful for Phase 5 scaling tests).
9. **Tags:** `Name=php-app-instance`, `Project=php-student-app`, `Environment=prod` (with **Tag instances: Yes**).
10. Click **Create launch template**.

---

## Step 6 — Create the Auto Scaling Group

1. **EC2 → Auto Scaling Groups → Create an Auto Scaling group**.
2. **Name:** `php-app-asg` · **Launch template:** `php-app-lt` (Latest version) → **Next**.
3. **Choose VPC and subnets:**
   - **VPC:** `php-app-vpc`
   - **Subnets:** select **`private-1a`** and **`private-1b`** (both private subnets, 2 AZs) → **Next**
4. **Configure advanced options:**
   - **Load balancing:** leave **No load balancer** for now (Phase 4 attaches the ALB)
   - **Health checks:** **EC2** only, **Health check grace period:** `240` seconds (user data needs time to install packages and bootstrap)
   - **Additional settings:** enable **Detailed CloudWatch monitoring** if not done in the template → **Next**
5. **Configure group size and scaling policies:**
   - **Desired capacity:** `2` · **Minimum capacity:** `2` · **Maximum capacity:** `4`
   - **Scaling policies → Target tracking scaling policy:**
     - **Target value:** `60` (% CPU)
     - **Metric:** Average CPU utilization of the Auto Scaling group
     - **Instances need:** `120` seconds warm-up (or `60` if not shown)
   - **Default cooldown:** `180` seconds → **Next**
6. **Add tags:** `Name=php-app-instance`, `Project=php-student-app`, `Environment=prod`, tick **Tag New Instances**.
7. **Review → Create Auto Scaling group**.

Two instances launch — one in each private subnet. Wait ~5–10 minutes for user data to finish (`Instance status: running` + **Status check: 2/2 passed**).

---

## Step 7 — Verify Phase 3

### Console
- **EC2 → Instances:** 2 instances named `php-app-instance`, **Private IPv4 only** (no public IP), one in each AZ, IAM role `php-app-ec2-role`, security group `sg-app`.
- **Auto Scaling Groups → `php-app-asg` → Activity history:** 2 successful launches; scaling policy `cpu-target-60` active.
- **Systems Manager → Session Manager → Start session** → choose one instance → run:
  ```bash
  curl -s http://127.0.0.1/health.php
  ```
  Expected: `{"status":"ok","db":"ok",...}` with the instance's ID and AZ.
- Check `/var/log/php-app-user-data.log` for `=== Bootstrap complete ===`.

### Automated end-to-end smoke test (via SSM Run Command)
[`tests/smoke-test.sh`](../tests/smoke-test.sh) tests health, schema, login, CRUD, image upload to S3, image retrieval, session row in DB, and **session persistence across instances**:
```powershell
powershell -ExecutionPolicy Bypass -File tests\phase3-verify.ps1
```
This verifies the CloudFormation stack, Launch Template and ASG settings, then runs `tests/smoke-test.sh` on a real instance with the peer instance's private IP, and finally checks that verification completes cleanly.

---

**✅ Phase 3 complete.** Next: **Phase 4 — Application Load Balancer, Target Group, `/health.php` health checks, Listener and ASG → ALB health check integration.** Reply **"continue"** when ready.
