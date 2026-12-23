# Phase 6 — Common Errors & Fixes, Cost Estimate, and Full Cleanup

## 1. Common errors and how to fix them

| # | Error / Symptom | Cause | Fix |
| --- | --- | --- | --- |
| 1 | `The Vpc Endpoint Service 'com.ap-south-1.s3' does not exist` | Wrong Gateway endpoint service name | Use **`com.amazonaws.<region>.s3`** (e.g. `com.amazonaws.ap-south-1.s3`) |
| 2 | CloudFormation: `Requires capabilities: [CAPABILITY_NAMED_IAM]` | Template creates named IAM role/profile | Console: tick *"I acknowledge that AWS CloudFormation might create IAM resources with custom names"*; CLI: `--capabilities CAPABILITY_NAMED_IAM` |
| 3 | Early validation: `AWS::SSM::Parameter Type=SecureString` rejected | CloudFormation blocks SecureString parameters to avoid secrets in templates | Create it manually in Console or via `scripts/store-db-password.ps1` (`aws ssm put-parameter --type SecureString`) |
| 4 | `Parameter 'UserDataBase64' length is greater than 4096` | CFN parameters max 4 KB; full user data is larger | Store rendered user data at `s3://<bucket>/scripts/user-data.sh` and use a tiny `!Base64 Fn::Sub` bootstrap (or paste full script directly in the EC2 Console) |
| 5 | `PropertyValidation` failure on `AWS::AutoScaling::ScalingPolicy` | Used `TargetTrackingScalingPolicyConfiguration` (that belongs to *Application* Auto Scaling) | EC2 Auto Scaling requires **`TargetTrackingConfiguration`** (no `ScaleInCooldown`/`ScaleOutCooldown` there) |
| 6 | `Load balancer attribute key 'idle_timeout.seconds' is not recognized` | Wrong ALB attribute key | Use **`idle_timeout.timeout_seconds`** |
| 7 | `No match for argument: mariadb` / `php` on Amazon Linux 2023 | AL2023 uses modular PHP 8.x packages | Install `httpd php8.3 php8.3-cli php8.3-common php8.3-mysqlnd php8.3-mbstring php8.3-xml php8.3-modphp mariadb105` |
| 8 | `image.php` returns 404 / `aws: [ERROR] Unknown options: --dest` | `aws s3api get-object` takes a **positional** outfile, unlike `aws s3 cp --dest` | Pass the destination path as the last positional argument (fixed in `app/src/S3Uploader.php`) |
| 9 | RDS: `You can't create a ... Multi-AZ instance because at least 2 subnets must exist in Availability Zones with sufficient capacity` | That AZ pair lacks capacity for the chosen class/storage | Choose a different AZ pair (e.g. `ap-south-1b` + `ap-south-1c`), try `gp2` or `db.t4g.small`; keep DB subnet group in ≥2 AZs |
| 10 | ALB targets unhealthy, `/health.php` returns `503` | PHP cannot reach RDS: wrong password in SSM, `sg-rds` inbound not from `sg-app`, or RDS still creating | Check `/var/log/php-app-user-data.log`, verify `sg-app → sg-rds :3306`, confirm `aws ssm get-parameter --with-decryption`, check RDS status |
| 11 | `502 Bad Gateway` / `504 Gateway Timeout` | `httpd` down, PHP fatal error, or user data failed (no app files) | Session Manager → `systemctl status httpd`, `tail -f /var/log/php-app-user-data.log`, `/var/log/httpd/error_log`, `/var/log/php-app/php-error.log` |
| 12 | Image upload `AccessDenied` | IAM role lacks `s3:PutObject` on `uploads/*`, or HTTP (non-TLS) request hit S3 bucket policy | Verify inline policy `StudentImagesObjectAccess` and HTTPS-only bucket policy; uploads use the S3 Gateway VPC Endpoint |
| 13 | User logged out on refresh | PHP using local file sessions instead of DB, or `sessions` table missing | Confirm `DbSessionHandler` is active, `CREATE TABLE IF NOT EXISTS sessions` ran, and ALB **stickiness is OFF** (so you actually test shared sessions) |
| 14 | `InvalidGroupId.Malformed` in PowerShell CLI | Comma-joined IDs passed as one quoted Windows argument | Pass IDs as separate arguments (`--group-ids $a $b $c`) or use JSON via `--cli-input-json file://...` |
| 15 | CFN delete VPC fails with `PrivateSubnet1`, `SGRDS` in use | RDS ENI or dependent SG still exists when VPC is deleted | Delete in reverse order: ALB/ASG → Launch Template → RDS → IAM/S3/SSM → NAT/EIP → VPC; wait for RDS status `deleted` |
| 16 | SSM `GetParameter` returns `ParameterNotFound` at boot | Parameter name typo or IAM `ssm:GetParameter` resource ARN mismatch | Exact names under `/php-student-app/*`; IAM resource `arn:aws:ssm:<region>:<acct>:parameter/php-student-app/*` |
| 17 | `kms:Decrypt` AccessDenied on DB password | Role cannot decrypt the `alias/aws/ssm` SecureString | Allow `kms:Decrypt` with condition `kms:ViaService = ssm.<region>.amazonaws.com` |
| 18 | Direct `curl http://<EC2-private-IP>/` times out | **Expected!** `sg-app` allows inbound :80 only from `sg-alb` | Test through the ALB DNS name only |
| 19 | SSM `InvalidInstanceId: Instances not in a valid state` right after scale-out | New EC2 instance has not registered with SSM Agent yet (~1–2 min) | Retry `send-command` per instance with backoff (implemented in `tests/phase5-run-all.ps1`) |
| 20 | CloudFormation delete fails on `ImageBucket`: `The bucket you tried to delete is not empty. You must delete all versions` | Bucket versioning is ON, so CFN cannot delete old versions/delete markers | Delete all object versions and delete markers before deleting the stack (implemented in `scripts/cleanup-all.ps1`) |

## 2. Estimated monthly cost — `ap-south-1` (Mumbai), On-Demand, 24×7

| Resource | Configuration | Approx. monthly |
| --- | --- | --- |
| EC2 × 2 (ASG min) | `t3.micro`, 8 GiB gp3 | **~$30** |
| EC2 scale-out | up to 2 extra `t3.micro` when CPU > 60% | $0 when idle, ~$15 each when running |
| Application Load Balancer | 1 ALB + ~5 LCU light traffic | **~$20** |
| RDS MySQL Multi-AZ | `db.t4g.micro` × 2 + 20 GiB gp2/gp3 | **~$28–$35** (`db.t4g.small`: ~$55–$65) |
| NAT Gateway × 2 | 2 × $0.045/hr + data processing | **~$66–$75** |
| S3 bucket | < 1 GB images + app bundle | **~$1** |
| SSM Parameter Store | 7 Standard parameters | **Free** |
| EIP × 2 | Attached to NAT Gateways | **Free** (only unattached EIPs cost ~$3.60/mo each) |
| CloudWatch | Basic metrics/logs | **~$0–$3** (detailed monitoring adds ~$4.20 for 2 instances) |
| **Total (idle baseline)** | | **≈ $145–$160 / month** |

**Biggest cost levers:**
- **NAT Gateways (~$66/mo):** Two are required for true AZ-independent outbound internet; a single NAT halves this but creates a single AZ failure point. Avoid NAT data charges for S3 by using the **free S3 Gateway VPC Endpoint** (already included). EC2 instance-only egress can also use VPC endpoints for SSM/CloudWatch to reduce NAT usage.
- **RDS Multi-AZ:** ~2× single-AZ cost; this is the price of automatic failover with no data loss.
- **Free Tier:** 12-month free tier can cover some EC2/RDS/ALB hours, but **NAT Gateways are not free tier**.
- **Learning tip:** Destroy the stack when not studying; `scripts/cleanup-all.ps1` does it in ~10 minutes.

## 3. Delete all resources (in this exact order)

### Console cleanup
1. **EC2 → Auto Scaling Groups** → delete `php-app-asg` (terminates all EC2 instances).
2. **EC2 → Load Balancers** → delete `php-app-alb`; then **Target Groups** → delete `php-app-tg`.
3. **EC2 → Launch Templates** → delete `php-app-lt`.
4. **RDS → Databases** → `php-student-db` → **Actions → Delete** (disable deletion protection first if enabled; **uncheck** final snapshot for learning) → wait until deleted.
5. **RDS → Subnet groups** → delete `php-app-db-subnets`.
6. **S3** → empty bucket `php-student-app-phase2-student-images-<account>` (versioning is ON → click **Show versions** and delete all versions + delete markers) → delete bucket.
7. **Systems Manager → Parameter Store** → delete all 7 parameters under `/php-student-app/`.
8. **IAM → Instance profiles** → delete `php-app-instance-profile`; **Roles** → detach `AmazonSSMManagedInstanceCore`, delete inline `php-app-least-privilege`, delete `php-app-ec2-role`.
9. **VPC → NAT Gateways** → delete `nat-1a`, `nat-1b` → wait for `deleted` → **Elastic IPs** → release `eip-nat-1a`, `eip-nat-1b`.
10. **VPC → Your VPCs** → delete `php-app-vpc` (removes subnets, route tables, IGW, S3 endpoint, security groups).

### Automated cleanup (CloudFormation deployments)
```powershell
powershell -ExecutionPolicy Bypass -File scripts\cleanup-all.ps1
```
Deletes stacks **in reverse dependency order** (`phase4 → phase3 → phase2 → SecureString → phase1`) and empties/deletes the S3 bucket.

### Verify nothing is left
```powershell
aws cloudformation list-stacks --region ap-south-1 --query "StackSummaries[?StackStatus!='DELETE_COMPLETE'].StackName"
aws ec2 describe-vpcs --region ap-south-1 --query "Vpcs[?IsDefault==\`false\`].VpcId"
aws rds describe-db-instances --region ap-south-1 --query "DBInstances[*].DBInstanceIdentifier"
aws ssm describe-parameters --region ap-south-1 --query "Parameters[?starts_with(Name, '/php-student-app')].Name"
```
Only the default VPC should remain.
