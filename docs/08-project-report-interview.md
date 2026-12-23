# Phase 6 — Project Report Summary & Likely Interview Questions

## 1. Project report summary

### Objective
Deploy a PHP 8 CRUD application for student records (including image uploads) on AWS with **high availability**, **automatic scaling**, **automatic database failover**, **shared user sessions**, **least-privilege IAM**, and **no access keys in code** — built step-by-step from the AWS Management Console.

### Region & topology
- **Region:** `ap-south-1` (Mumbai); **2 Availability Zones** (`ap-south-1a`/`ap-south-1b`, or any two your account supports).
- **VPC `10.0.0.0/16`:** 2 public subnets (`10.0.1.0/24`, `10.0.2.0/24`) for ALB + NAT Gateways; 2 private subnets (`10.0.11.0/24`, `10.0.12.0/24`) for EC2 + RDS.
- **Routing:** IGW for public subnets; one NAT Gateway per AZ for private egress; free S3 Gateway VPC Endpoint for image uploads and app bundle downloads.

### Components
| Layer | Service / Configuration |
| --- | --- |
| Entry | Internet-facing **ALB** in both public subnets, HTTP :80 listener, `/health.php` health checks (2 healthy / 3 unhealthy, 15 s interval, 200 OK) |
| Compute | **Launch Template** (AL2023, `t3.micro`, IMDSv2 required, IAM instance profile, `sg-app`) + **ASG** (min 2 / desired 2 / max 4, CPU target tracking 60%, ELB health checks, 240 s grace period) |
| Application | Apache + **PHP 8.3** (modular `php8.3-modphp`, `php8.3-mysqlnd`), PDO prepared statements, CSRF tokens, MIME-validated ≤5 MB image uploads |
| Database | **RDS MySQL 8.0 Multi-AZ** (`db.t4g.micro`, 20 GiB encrypted gp2/gp3, private, `sg-rds`), DB subnet group spanning 2 AZs, 7-day backups |
| Sessions | Custom `DbSessionHandler` (`SessionHandlerInterface`) using `sessions` table + MySQL `GET_LOCK` for concurrency; ALB stickiness explicitly **OFF** |
| Storage | Private **S3 bucket** (block all public access, SSE-S3, versioning, deny HTTP), accessed only through EC2 **IAM role** via S3 Gateway VPC Endpoint |
| Secrets | **SSM Parameter Store**: DB host/port/name/user, SecureString password, S3 bucket, demo admin password; fetched at boot via IAM role into `/etc/php-app/config.php` (0640 root:apache) |
| Security | Chained security groups: `0.0.0.0/0 → sg-alb:80 → sg-app:80 → sg-rds:3306`; no SSH keys; IMDSv2; no public IPs on EC2/RDS |

### Design highlights
1. **AZ independence:** 2 NAT Gateways (one per AZ) and AZ-local private routes mean a single-AZ outage does not sever outbound access for the surviving AZ.
2. **Self-healing:** ALB removes unhealthy targets; ASG replaces failed EC2 instances automatically.
3. **Elasticity:** Target-tracking CPU policy scales from 2 to 4 instances and back, with no manual intervention.
4. **Stateless web tier:** PHP sessions live in the shared MySQL `sessions` table and images live in S3 — any instance can serve any request, so scale-out and RDS failover never break a logged-in user.
5. **Zero credentials in code:** EC2 IAM role + SSM SecureString + S3 Gateway Endpoint; credentials are temporary and automatically rotated by STS.
6. **Idempotent bootstrap:** `CREATE TABLE IF NOT EXISTS` in user data makes every newly launched instance safe to boot and identical via the Launch Template.

### Verification evidence (live AWS)
- **Phase 1:** 21/21 networking checks passed (CIDRs, DNS, 2 AZs, IGW, 2 NATs, routes, S3 endpoint, SG chain).
- **Phase 2:** 23/23 data/security checks passed (MySQL 8.0 Multi-AZ, private/encrypted, 2-AZ DB subnet group, private S3, IAM policy, 7 SSM parameters incl. decryptable SecureString).
- **Phase 3:** 13/13 compute checks + 10/10 live EC2 smoke tests passed (health, CSRF login, student create/delete with PNG upload, S3 head-object, image.php retrieval, session row in DB).
- **Phase 4:** 14/14 ALB checks passed (distribution across both instances, login + session persistence across both instances with **stickiness OFF**).
- **Phase 5:** Load balancing, CPU scale-out/scale-in, EC2 self-healing replacement, and RDS Multi-AZ failover verified against the running stack.

### Estimated cost
≈ **$145–$160/month** for the always-on baseline in `ap-south-1` (2 × `t3.micro`, ALB, RDS `db.t4g.micro` Multi-AZ, 2 NAT Gateways). NAT Gateways (~$66/mo) and RDS Multi-AZ are the main cost drivers; full teardown procedure is in `docs/07-errors-cost-cleanup.md`.

### Production hardening (next steps)
- HTTPS with **ACM certificate** on ALB (port 443, HTTP→HTTPS redirect), set `session.cookie.secure = true`, HSTS.
- **AWS WAF** + rate limiting, **CloudFront** for image delivery with signed URLs / OAC.
- **Secrets Manager** with automatic password rotation instead of static SSM password.
- **VPC endpoints** for SSM/CloudWatch/ECR to reduce NAT data charges, or **NAT Gateway per AZ** review against budget.
- **CloudWatch Alarms + SNS** on ALB 5XX, UnHealthyHostCount, RDS CPU/FreeStorage, ASG capacity.
- Enable **RDS deletion protection**, **backups/PITR**, and consider **Aurora Multi-AZ** or cross-region DR for stricter RTO/RPO.
- CI/CD with CodePipeline/CodeBuild, immutable AMIs or **ECS Fargate** containers, IaC (**Terraform / CDK**) for repeatable environments.

---

## 2. Likely interview questions (with concise answers)

### VPC & Networking
1. **Why public and private subnets?** Public subnets host the ALB and NAT Gateways (resources that must talk to the internet); EC2 and RDS stay private so they have no public IP and cannot be reached directly from the internet. A subnet is "public" only because its route table has `0.0.0.0/0 → IGW`.
2. **Why two NAT Gateways instead of one?** Each private subnet routes to a NAT in the **same AZ**. One NAT would be a single point of failure: if its AZ went down, the other AZ's private instances would lose outbound internet (updates, SSM, package downloads).
3. **What is a route table and how did you configure it?** Public RT: `0.0.0.0/0 → IGW`. Private RT-A: `0.0.0.0/0 → NAT-A`; Private RT-B: `0.0.0.0/0 → NAT-B`. Plus an S3 Gateway Endpoint route (`pl-... → vpce-...`) automatically added to associated RTs.
4. **Why an S3 Gateway VPC Endpoint?** S3 traffic stays inside the AWS network (never traverses NAT or the internet), improves security, and avoids NAT data-processing charges. Gateway endpoints are free; Interface endpoints (for SSM) charge hourly.
5. **Difference between Internet Gateway and NAT Gateway?** IGW allows bidirectional internet access for public subnets (inbound + outbound); NAT Gateway allows **outbound-only** for private subnets and blocks unsolicited inbound connections.
6. **Why two AZs?** High availability: ALB, ASG, and RDS Multi-AZ all require ≥2 AZs so a single AZ failure does not take down the application.

### Load Balancing & Scaling
7. **ALB vs NLB vs CLB?** ALB is Layer 7 (HTTP/HTTPS), supports path/host routing, health checks at HTTP level, and integrates with ECS/ASG — ideal for a web app. NLB is Layer 4 (TCP/UDP), ultra-low latency, static IP, for non-HTTP or extreme throughput. CLB is legacy.
8. **Why `/health.php` instead of `/`?** `/health.php` performs a lightweight `SELECT 1` against RDS and returns 200 (or 503 if DB is down) without writing a PHP session row. It detects real application/database health.
9. **Health check parameters?** HTTP GET `/health.php`, port 80, interval 15 s, timeout 5 s, healthy threshold 2, unhealthy threshold 3, success code 200. An instance is removed after ~45 s of failures.
10. **How does target tracking scaling work?** A CloudWatch metric (`ASGAverageCPUUtilization`) is compared to target 60%; ASG calculates the instance count needed and adds/removes instances, respecting cooldowns. Min 2, max 4 bounds cost and capacity.
11. **What is HealthCheckGracePeriod (240 s)?** Time after an instance launches during which ASG ignores health check failures so user data has time to install Apache/PHP and pass `/health.php` before ASG considers replacing it.
12. **What is deregistration delay?** 30 s connection draining: ALB stops sending new requests to a deregistering target and waits for in-flight requests to finish before removing it.
13. **How does ALB distribute traffic?** Default algorithm is round-robin across healthy targets in enabled AZs; `cross-zone load balancing` is enabled on the ALB by default.

### Database & Sessions
14. **What does RDS Multi-AZ do?** Provisions a synchronous standby in another AZ. Every commit is replicated synchronously; on primary failure RDS automatically promotes the standby (~60–120 s) and updates the DNS endpoint — no data loss, no application code change.
15. **Multi-AZ vs Read Replica?** Multi-AZ is for **HA/failover** (synchronous, same region, not for read scaling). Read replicas are **asynchronous** and used to scale read traffic or for cross-region DR; they can be promoted manually.
16. **Why store PHP sessions in the database?** With multiple EC2 instances behind an ALB, local file sessions are instance-local: the next request could land on another instance and appear logged out. A shared `sessions` table in RDS makes the web tier stateless. We disable ALB stickiness to prove this genuinely works.
17. **How do you prevent session race conditions?** `DbSessionHandler` uses MySQL `GET_LOCK('phpsess:<id>', 10)` on `read()` and `RELEASE_LOCK()` on `close()`/`destroy()`, so concurrent requests for the same session serialize safely.
18. **What happens to in-flight PHP requests during RDS failover?** Brief 503s until the endpoint points to the promoted primary; PHP creates a fresh PDO connection per request, so requests succeed automatically afterwards. Implementing retry/backoff in the DB layer improves the experience further.

### Security & IAM
19. **Why an IAM role instead of access keys?** EC2 receives short-lived temporary credentials via STS from the instance profile; they rotate automatically, are never stored on disk or in code, and can be scoped to exact S3 prefixes and SSM parameter ARNs.
20. **Explain the security group chain.** `sg-alb` allows :80 from `0.0.0.0/0`; `sg-app` allows :80 **only from `sg-alb`** (referenced by group ID, not CIDR); `sg-rds` allows :3306 **only from `sg-app`**. No EC2/RDS inbound rule permits internet traffic.
21. **How were DB credentials protected?** Master password stored as **SSM Parameter Store SecureString** (encrypted with `alias/aws/ssm`), read at boot via IAM role with `ssm:GetParameter` + `kms:Decrypt` (scoped with `kms:ViaService`), written to `/etc/php-app/config.php` with mode `0640 root:apache` — never committed to Git or S3.
22. **What is IMDSv2 and why require it?** Instance Metadata Service v2 requires a PUT-issued session token before reading metadata (`169.254.169.254`), mitigating SSRF-based credential theft. Launch Template sets `HttpTokens: required`, hop limit 1.
23. **How are uploads secured?** 5 MB limit, `finfo` MIME allowlist (JPEG/PNG/GIF/WebP), randomized 32-hex-char S3 key under `uploads/`, private bucket with block-all-public-access, SSE-S3, TLS-only bucket policy, IAM role limited to `uploads/*`, retrieval via `image.php` with strict key regex validation (prevents path traversal).

### Operations, Cost & Troubleshooting
24. **What do you do if targets are unhealthy?** Check `/var/log/php-app-user-data.log`, `systemctl status httpd`, `/health.php` response, `sg-app → sg-rds :3306`, SSM parameter values, and RDS status. Common causes: failed package install, wrong DB password, or SG misconfiguration.
25. **Why 502 Bad Gateway?** ALB could not establish a connection to a healthy target — Apache not listening, wrong target port, or instance terminated mid-request. Check target group health and Apache logs.
26. **How do you estimate monthly cost?** Sum on-demand hourly prices × 730 h: 2 × `t3.micro` (~$30), ALB + LCU (~$20), RDS Multi-AZ + storage (~$30), 2 NAT Gateways (~$66), S3/SSM (~$1) ≈ **$145–$160/mo**. Remember NAT Gateways are not in the free tier.
27. **How would you reduce cost without losing HA?** Keep 2 NAT Gateways if AZ independence is required; otherwise 1 NAT cuts ~$33/mo (at the cost of a single AZ egress failure). Use VPC endpoints for AWS APIs, right-size RDS/EC2, use Savings Plans/Reserved Instances for steady workloads, and delete the environment when not in use.
28. **How do you delete everything cleanly?** Reverse dependency order: ASG → ALB/Target Group → Launch Template → RDS → S3 bucket (all versions) → SSM parameters → IAM profile/role → NAT Gateways → EIPs → VPC. `scripts/cleanup-all.ps1` automates the CloudFormation version.
29. **What would you change for production?** HTTPS/ACM + secure cookies, Secrets Manager rotation, WAF, CloudWatch alarms + SNS, deletion protection + PITR backups, CI/CD with immutable artifacts, Terraform/CDK IaC, and load testing to tune ASG thresholds.
30. **How did you verify high availability rather than just assuming it?** Live tests: repeated ALB health requests showing both instance IDs/AZs; CPU load triggering scale-out and scale-in; terminating an ASG instance and confirming automatic replacement with 2 healthy targets; forcing RDS Multi-AZ failover and confirming the app recovered without code changes; logging in once and staying authenticated while requests alternated between instances with ALB stickiness disabled.
