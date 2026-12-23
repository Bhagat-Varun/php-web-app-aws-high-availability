# PHP Student Records CRUD App — Highly Available & Scalable on AWS

A beginner-friendly, console-driven, step-by-step blueprint for deploying a PHP 8 CRUD application (student records with image upload) on AWS with high availability, scalability, and zero access keys in code.

- **Region:** `ap-south-1` (Mumbai) — change to your own region if needed
- **Availability Zones:** `ap-south-1a`, `ap-south-1b`
- **Deployment method:** AWS Management Console (every click documented)
- **Optional automation:** CloudFormation templates in `infra/` used to verify each phase end-to-end

## Architecture at a glance

```
Internet
   │
   ▼
Application Load Balancer (public subnets, 2 AZs, health checks)
   │  sg-alb → sg-app :80
   ▼
Auto Scaling Group (min 2 / desired 2 / max 4, CPU 60%)
   │  EC2: Amazon Linux 2023 + Apache + PHP 8 (private subnets, Launch Template)
   ├──────────────► RDS MySQL Multi-AZ (private subnets, sg-app → sg-rds :3306)
   │                   └── PHP sessions stored in DB table `sessions`
   ├──────────────► S3 bucket (uploaded images, via IAM Instance Role + VPC Endpoint)
   └──────────────► SSM Parameter Store (DB credentials, no secrets in code)
```

Full diagram and service explanation: [`docs/01-architecture.md`](docs/01-architecture.md)

## Phase roadmap

| Phase | Scope | Status | Docs |
| --- | --- | --- | --- |
| **1** | Architecture, VPC, subnets, routing, NAT, S3 endpoint, security groups | ✅ Built & verified in AWS | [01-architecture.md](docs/01-architecture.md), [02-vpc-and-networking.md](docs/02-vpc-and-networking.md) |
| 2 | RDS MySQL Multi-AZ, DB schema, SSM secrets, IAM role & S3 bucket | ✅ Built & verified in AWS | [03-database-iam-s3.md](docs/03-database-iam-s3.md) |
| 3 | Launch Template, user data, PHP application code, ASG | ✅ Built & verified in AWS | [04-launch-template-asg.md](docs/04-launch-template-asg.md) |
| 4 | Application Load Balancer, target group, health checks, listeners | ✅ Built & verified in AWS | [05-load-balancer.md](docs/05-load-balancer.md) |
| 5 | Tests: load balancing, auto scaling, failover, session persistence | ⏳ Awaiting confirmation | — |
| 6 | Common errors, cost estimate, full resource cleanup, project report & interview questions | ⏳ Awaiting confirmation | — |

## Repository layout

```
docs/          Console setup guides, one file per phase, in exact order
diagrams/      Architecture diagram (Mermaid source + SVG)
infra/         CloudFormation templates (optional 1-click / verification)
app/           PHP application source code (added in Phase 3)
db/            SQL schema & shared session table
scripts/       Helper scripts (SSM secrets, EC2 user data in Phase 3)
tests/         Verification and load/failover test scripts
```

> **Cost notice:** Every phase is verified on real AWS resources and then the verification stack is deleted so an idle account does not accrue charges. Follow the console guides to build your permanent environment, or deploy the CloudFormation templates and delete them when finished (see Phase 6 cleanup).
