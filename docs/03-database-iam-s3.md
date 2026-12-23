# Phase 2 — Console Setup: RDS Multi-AZ, Schema, S3, IAM Role & SSM Secrets

**Prerequisite:** Phase 1 VPC (`php-app-vpc`), subnets, NAT gateways, S3 endpoint and security groups must exist.
**Region:** `ap-south-1` · **Estimated time:** 25–40 minutes (Multi-AZ RDS takes ~10–15 min to create)
**Cost of this phase:** RDS `db.t4g.micro` Multi-AZ ≈ $0.034/hr × 2 ≈ $50/month + 20 GB gp3 ≈ $2/month; S3 & SSM negligible (standard tier parameters free).

> Do **not** put DB passwords in PHP files, user data, or GitHub. We store the password in **SSM Parameter Store (SecureString)** and read it at boot / runtime with the EC2 IAM role.

---

## Step 1 — Create the DB Subnet Group

RDS needs to know which **private** subnets it may use, in two different AZs.

1. Open **RDS → Subnet groups → Create DB subnet group**.
2. Settings:
   - **Name:** `php-app-db-subnets`
   - **Description:** `Private subnets for PHP student app MySQL Multi-AZ`
   - **VPC:** `php-app-vpc`
   - **Availability Zones:** select `ap-south-1a` and `ap-south-1b`
   - **Subnets:** select `private-1a` (`10.0.11.0/24`) and `private-1b` (`10.0.12.0/24`)
3. Click **Create**.

---

## Step 2 — Create the RDS MySQL Multi-AZ Instance

1. **RDS → Databases → Create database**.
2. **Choose a database creation method:** Standard create
3. **Engine options:** **MySQL** · **Version:** MySQL 8.0 (latest 8.0.x)
4. **Templates:** **Production** (or Dev/Test if you want cheaper backups for learning — Multi-AZ is still selectable)
5. **Settings:**
   - **DB instance identifier:** `php-student-db`
   - **Master username:** `phpadmin`
   - **Master password:** choose a strong 16+ character alphanumeric password (e.g. generated in a password manager). **Save it temporarily in your password manager only** — you'll put it into SSM in Step 3 and then never need it in code.
   - **Confirm master password:** same value
6. **Instance configuration:** `db.t4g.micro` (Burstable, 2 vCPU / 1 GiB; upgrade to `db.t4g.small` if Micro Multi-AZ is unavailable in your account)
7. **Storage:**
   - **Storage type:** General Purpose SSD (gp3)
   - **Allocated storage:** 20 GiB
   - **Enable storage autoscaling:** optional (Off for predictable cost)
8. **Availability & durability:**
   - **Deploy a Multi-AZ DB instance:** **Yes (Create a standby instance)** ← this is the failover requirement
9. **Connectivity:**
   - **Virtual private cloud (VPC):** `php-app-vpc`
   - **Subnet group:** `php-app-db-subnets`
   - **Public access:** **No** ← critical
   - **VPC security groups:** select **`sg-rds`** only (remove the default VPC security group)
   - **Database port:** `3306`
10. **Security:** leave **Enable encryption** checked (default, AES-256 using the AWS-managed `aws/rds` KMS key)
11. **Additional configuration:**
    - **Initial database name:** `studentapp`
    - **Backup retention period:** 7 days
    - **Deletion protection:** **Disable** for the learning environment (so Phase 6 cleanup is easy; enable it in real production)
    - **Auto minor version upgrade:** Enable
12. Click **Create database**. Wait until status is **Available**, then note the **Endpoint** (looks like `php-student-db.xxxxxxxxxxxx.ap-south-1.rds.amazonaws.com`) and confirm **Multi-AZ** shows the standby AZ.

> **Why Multi-AZ:** RDS synchronously replicates every transaction to a standby in the other AZ. If the primary AZ fails, RDS automatically promotes the standby (~60–120 s) and updates the DNS endpoint — your PHP config keeps the same hostname.

---

## Step 3 — Store Secrets & Config in SSM Parameter Store

Open **Systems Manager → Parameter Store → Create parameter** and create these six parameters. Copy the exact names — user data in Phase 3 reads them.

| Parameter name | Tier | Type | Value |
| --- | --- | --- | --- |
| `/php-student-app/db/host` | Standard | String | RDS endpoint from Step 2 |
| `/php-student-app/db/port` | Standard | String | `3306` |
| `/php-student-app/db/name` | Standard | String | `studentapp` |
| `/php-student-app/db/user` | Standard | String | `phpadmin` |
| `/php-student-app/db/password` | Standard | **SecureString** | Your master password from Step 2 |
| `/php-student-app/s3/bucket` | Standard | String | Bucket name created in Step 4 |
| `/php-student-app/app/admin-password` | Standard | String | Demo app login password for user `admin` (change for real deployments) |

> Use the default KMS key `alias/aws/ssm` for the SecureString. The EC2 IAM role in Step 5 gets `ssm:GetParameter` + `kms:Decrypt` for that key.
> **Automation note:** CloudFormation intentionally cannot create `SecureString` parameters, so the optional template `infra/phase2-data-iam.yaml` creates the five String parameters and you create this one via Console or `powershell -File scripts/store-db-password.ps1 -Password '<your-password>'`.

---

## Step 4 — Create the S3 Bucket for Uploaded Images

1. **S3 → Buckets → Create bucket**.
2. Settings:
   - **Bucket name:** globally unique, e.g. `bhagat-php-student-images-ap-south-1` (lowercase, no underscores)
   - **AWS Region:** `ap-south-1`
   - **Object Ownership:** ACLs disabled (recommended)
   - **Block Public Access:** **Block all public access** (all 4 boxes checked) ← images are served through PHP, never public S3 URLs
   - **Bucket versioning:** Enable (optional, protects against accidental overwrite)
   - **Default encryption:** **Server-side encryption with Amazon S3 managed keys (SSE-S3 / AES256)**
3. Click **Create bucket**.
4. Open the bucket → **Permissions → Bucket policy → Edit** and paste (replace `<YOUR-BUCKET-NAME>`):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "DenyInsecureTransport",
      "Effect": "Deny",
      "Principal": "*",
      "Action": "s3:*",
      "Resource": ["arn:aws:s3:::<YOUR-BUCKET-NAME>", "arn:aws:s3:::<YOUR-BUCKET-NAME>/*"],
      "Condition": { "Bool": { "aws:SecureTransport": "false" } }
    }
  ]
}
```

> The bucket remains private; the application accesses it over the **S3 Gateway VPC Endpoint** (Phase 1 Step 6) using temporary credentials from the IAM role in Step 5. **Zero access keys anywhere.**

---

## Step 5 — Create the IAM Role & Instance Profile for EC2

1. **IAM → Roles → Create role**.
2. **Trusted entity type:** AWS service · **Use case:** **EC2** → **Next**.
3. **Add permissions:** start with **AmazonSSMManagedInstanceCore** (lets you use Session Manager instead of SSH keys) → **Next**.
4. **Role name:** `php-app-ec2-role` → **Create role**.
5. Open `php-app-ec2-role` → **Permissions → Add permissions → Create inline policy** → **JSON** tab → paste the policy below (replace `<YOUR-BUCKET-NAME>` and `<ACCOUNT-ID>`):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ReadAppConfig",
      "Effect": "Allow",
      "Action": ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"],
      "Resource": "arn:aws:ssm:ap-south-1:<ACCOUNT-ID>:parameter/php-student-app/*"
    },
    {
      "Sid": "DecryptDbPassword",
      "Effect": "Allow",
      "Action": ["kms:Decrypt"],
      "Resource": "arn:aws:kms:ap-south-1:<ACCOUNT-ID>:key/alias/aws/ssm"
    },
    {
      "Sid": "StudentImagesObjectAccess",
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"],
      "Resource": "arn:aws:s3:::<YOUR-BUCKET-NAME>/uploads/*"
    },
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
    },
    {
      "Sid": "CloudWatchLogs",
      "Effect": "Allow",
      "Action": ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"],
      "Resource": "arn:aws:logs:ap-south-1:<ACCOUNT-ID>:log-group:/php-student-app/*"
    }
  ]
}
```

> **KMS note:** `alias/aws/ssm` is an AWS-managed key. If `kms:Decrypt` on the alias ARN is rejected by IAM policy validation, use `"Resource": "*"` with condition `"kms:ViaService": "ssm.ap-south-1.amazonaws.com"` (least-privilege equivalent for SSM decryption). CloudFormation uses the latter form automatically.

6. **Review policy:** name `php-app-least-privilege` → **Create policy**.
7. **Instance profile** (required by EC2): in the role's **Summary** page copy the Instance ARN? No — go to **IAM → Instance profiles → Create instance profile**, name `php-app-instance-profile`, then **Add role → `php-app-ec2-role`**. (Console may auto-create a profile with the same name as the role; if `php-app-ec2-role` profile already exists, you may use that instead — Phase 3 Launch Template takes the **Instance profile** name.)

---

## Step 6 — Optional: Tighten `sg-app` Outbound Rules

Now that `sg-rds` exists, you can replace the default "All traffic" egress on `sg-app`:

1. **EC2 → Network & Security → Security Groups → `sg-app` → Outbound rules → Edit outbound rules**.
2. Delete the `All traffic / 0.0.0.0/0` rule, then add:
   | Type | Port | Destination | Reason |
   | --- | --- | --- | --- |
   | Custom TCP | 3306 | `sg-rds` | Database queries only |
   | HTTPS | 443 | `0.0.0.0/0` | S3 via VPC endpoint, SSM Parameter Store, yum/SSM agent via NAT |
   | DNS | 53 | `10.0.0.2` (VPC DNS resolver) | Name resolution for RDS/SSM/S3 |
3. **Save rules**. Inbound stays `HTTP :80 from sg-alb`.

> Deletion order reminder (Phase 6): delete Phase 2+ stacks **before** Phase 1's VPC stack, because `sg-app` now references `sg-rds`.

---

## Step 7 — Database Schema

The SQL script is in [`db/schema.sql`](../db/schema.sql). It creates:

- `students` — student records with `image_key` pointing to the S3 object key (`uploads/<uuid>.<ext>`).
- `sessions` — shared PHP session storage (`id`, `payload`, `last_activity`) so a user stays logged in when the ALB routes their next request to a different EC2 instance.

**You do not need to run it manually yet:** the user data script in Phase 3 fetches these SQL statements from SSM/S3 and applies them automatically on first boot (idempotently with `CREATE TABLE IF NOT EXISTS`). To apply manually from an EC2 instance that has the app security group:

```bash
aws ssm get-parameter --name /php-student-app/db/password --with-decryption --region ap-south-1 --query 'Parameter.Value' --output text
mysql -h <RDS-ENDPOINT> -u phpadmin -p studentapp < /path/to/schema.sql
```

---

## Step 8 — Verify Phase 2

| Check | Expected |
| --- | --- |
| RDS → `php-student-db` | Status **Available**, Engine **MySQL 8.0**, **Multi-AZ**, **Public access: No**, SG `sg-rds`, encrypted |
| RDS → Subnet groups → `php-app-db-subnets` | `private-1a` + `private-1b` in 2 AZs |
| SSM Parameter Store | All 6 parameters exist; `/php-student-app/db/password` shows type **SecureString** |
| S3 → bucket | Block all public access **On**, SSE-S3 encryption **On**, deny-insecure-transport policy |
| IAM → Roles → `php-app-ec2-role` | Trusted by `ec2.amazonaws.com`, inline policy scoped to your bucket + `/php-student-app/*` |

Automated check (after deploying `infra/phase2-data-iam.yaml`): `powershell -ExecutionPolicy Bypass -File tests\phase2-verify.ps1`

> **Optional one-click path:** deploy Phase 1 stack, then `infra/phase2-data-iam.yaml` (pass VPC/subnet/SG IDs from Phase 1 outputs + `DBPassword`; acknowledge **CAPABILITY_NAMED_IAM**), then run `scripts/store-db-password.ps1` to create the SecureString.

---

**✅ Phase 2 complete.** Next: **Phase 3 — Launch Template, EC2 user data, complete PHP CRUD app with DB-backed sessions and S3 uploads, and the Auto Scaling Group.** Reply **"continue"** when ready.
