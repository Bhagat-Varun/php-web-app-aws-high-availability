# PHP Student Records CRUD App — Highly Available & Scalable on AWS

A beginner-friendly, console-driven, step-by-step blueprint for deploying a PHP 8 CRUD application (student records with image upload) on AWS with high availability, scalability, automatic DB failover, and **zero access keys in code**.

- **Region:** `ap-south-1` (Mumbai) — change to your own region if needed
- **Availability Zones:** 2 AZs (e.g. `ap-south-1a` + `ap-south-1b`; use any two with capacity)
- **Deployment method:** AWS Management Console (every click documented)
- **Optional automation:** CloudFormation templates in `infra/` (used to build and verify every phase on live AWS)

## Architecture at a glance

```
Internet
   │ HTTP :80
   ▼
Application Load Balancer (public subnets, 2 AZs, /health.php health checks)
   │  sg-alb -> sg-app :80     (stickiness OFF)
   ▼
Auto Scaling Group (min 2 / desired 2 / max 4, CPU target 60%, ELB health checks)
   │  EC2: Amazon Linux 2023 + Apache + PHP 8.3 (private subnets, Launch Template)
   ├──────────────► RDS MySQL 8.0 Multi-AZ (private subnets, sg-app -> sg-rds :3306)
   │                   └── students + sessions tables (DB-backed PHP sessions)
   ├──────────────► S3 bucket (uploaded images, via IAM Instance Role + VPC Endpoint)
   └──────────────► SSM Parameter Store (DB credentials, SecureString)
```

Full diagram: [`diagrams/architecture.svg`](diagrams/architecture.svg) · Mermaid source: [`diagrams/architecture.mmd`](diagrams/architecture.mmd)

## Phase roadmap (all 6 phases built & verified on live AWS)

| Phase | Scope | Status | Docs | CloudFormation |
| --- | --- | --- | --- | --- |
| **1** | Architecture, VPC, subnets, routing, NAT, S3 endpoint, security groups | ✅ Verified (21/21) | [01-architecture.md](docs/01-architecture.md), [02-vpc-and-networking.md](docs/02-vpc-and-networking.md) | `infra/phase1-vpc.yaml` |
| **2** | RDS MySQL Multi-AZ, DB schema, SSM secrets, IAM role & S3 bucket | ✅ Verified (23/23) | [03-database-iam-s3.md](docs/03-database-iam-s3.md) | `infra/phase2-data-iam.yaml` |
| **3** | Launch Template, EC2 user data, PHP CRUD app, ASG | ✅ Verified (13/13 + 10/10 smoke) | [04-launch-template-asg.md](docs/04-launch-template-asg.md) | `infra/phase3-compute.yaml` |
| **4** | Application Load Balancer, target group, health checks, listener | ✅ Verified (14/14) | [05-load-balancer.md](docs/05-load-balancer.md) | `infra/phase4-alb.yaml` |
| **5** | Tests: load balancing, CPU scaling, self-healing, RDS failover | ✅ All passed | [06-tests-and-verification.md](docs/06-tests-and-verification.md) | `tests/phase5-run-all.ps1` |
| **6** | Common errors, cost, cleanup, project report & interview questions | ✅ Complete | [07-errors-cost-cleanup.md](docs/07-errors-cost-cleanup.md), [08-project-report-interview.md](docs/08-project-report-interview.md) | `scripts/cleanup-all.ps1` |

## Repository layout

```
docs/          Console setup guides in exact order (01-08)
diagrams/      Architecture diagram (Mermaid source + SVG)
infra/         CloudFormation templates for optional one-click deployment
app/           Complete PHP 8 application (CRUD, DB sessions, S3 uploads)
db/            SQL schema (students + shared sessions)
scripts/       User data template, app uploader, secret helper, full cleanup
tests/         Verification scripts for every phase + EC2 smoke test
```

## Quick start (Console path)

Follow `docs/01` → `docs/08` in order. For the automated path:

```powershell
# 1. Phase 1 VPC (optional AZ overrides if your AZ pair lacks RDS capacity)
aws cloudformation deploy --stack-name php-student-app-phase1 --template-file infra/phase1-vpc.yaml --region ap-south-1 --parameter-overrides AZ1=ap-south-1b AZ2=ap-south-1c

# 2. Phase 2 data & IAM (supply DBPassword; acknowledge CAPABILITY_NAMED_IAM)
#    then store the SecureString:
powershell -File scripts/store-db-password.ps1 -Password '<same-password>'

# 3. Upload app bundle + rendered user data to S3
powershell -File scripts/upload-app.ps1 -Bucket '<bucket-from-phase2-outputs>'

# 4. Phase 3 compute, Phase 4 ALB, then attach TargetGroupArn to Phase 3 ASG

# 5. Verify
powershell -File tests/phase1-verify.ps1
powershell -File tests/phase2-verify.ps1
powershell -File tests/phase3-verify.ps1
powershell -File tests/phase4-verify.ps1
powershell -File tests/phase5-run-all.ps1 -RunAutoScaling -RunSelfHealing -RunRDSFailover

# 6. Delete everything in the correct order
powershell -File scripts/cleanup-all.ps1
```

> **Cost notice:** All verification resources in this account were deleted after testing so no idle charges accrue. Estimated always-on cost if you deploy permanently: **~$145–$160/month** in `ap-south-1` (see `docs/07-errors-cost-cleanup.md`).
