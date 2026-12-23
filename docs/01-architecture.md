# Phase 1 — Architecture & Service Explanation

## 1. Architecture diagram

Mermaid source: [`diagrams/architecture.mmd`](../diagrams/architecture.mmd) · Static image: [`diagrams/architecture.svg`](../diagrams/architecture.svg)

```mermaid
flowchart TB
    Users["Users / Browser<br/>HTTP :80"]

    subgraph VPC["VPC 10.0.0.0/16 — ap-south-1 (Mumbai), 2 Availability Zones"]
        IGW["Internet Gateway"]

        subgraph AZ1["Availability Zone ap-south-1a"]
            subgraph Pub1["Public Subnet 10.0.1.0/24"]
                ALB["Application Load Balancer<br/>health check: /health.php<br/>sg-alb"]
                NAT1["NAT Gateway 1 + EIP"]
            end
            subgraph Priv1["Private Subnet 10.0.11.0/24"]
                EC2A["EC2 #1 — AL2023, Apache, PHP 8<br/>Launch Template + Instance Profile<br/>sg-app"]
                RDSPrimary["RDS MySQL Primary<br/>Multi-AZ, encrypted<br/>sg-rds"]
            end
        end

        subgraph AZ2["Availability Zone ap-south-1b"]
            subgraph Pub2["Public Subnet 10.0.2.0/24"]
                NAT2["NAT Gateway 2 + EIP"]
            end
            subgraph Priv2["Private Subnet 10.0.12.0/24"]
                EC2B["EC2 #2..#4 — ASG min 2 / desired 2 / max 4<br/>Launch Template + Instance Profile<br/>sg-app"]
                RDSStandby["RDS MySQL Standby<br/>synchronous replica"]
            end
        end

        S3EP["S3 Gateway VPC Endpoint"]
        ASG["Auto Scaling Group<br/>CPU target 60%"]
    end

    S3[("S3 Bucket<br/>student-images<br/>(IAM role only, no keys)")]
    SSM[("SSM Parameter Store<br/>DB host / user / password")]
    CW["CloudWatch<br/>logs, metrics, alarms"]

    Users -->|":80"| IGW
    IGW --> ALB
    ALB -->|"sg-alb → sg-app :80"| EC2A
    ALB -->|"sg-alb → sg-app :80"| EC2B
    ASG -.-> EC2A
    ASG -.-> EC2B
    EC2A -->|"sg-app → sg-rds :3306"| RDSPrimary
    EC2B -->|"sg-app → sg-rds :3306"| RDSPrimary
    RDSPrimary -.->|"synchronous replication"| RDSStandby
    EC2A -->|"HTTPS via VPC endpoint"| S3EP
    EC2B -->|"HTTPS via VPC endpoint"| S3EP
    S3EP --> S3
    EC2A -->|"HTTPS"| SSM
    EC2B -->|"HTTPS"| SSM
    EC2A -->|"logs/metrics"| CW
    EC2B -->|"logs/metrics"| CW
    EC2A --> NAT1
    EC2B --> NAT2
    NAT1 --> IGW
    NAT2 --> IGW
```

## 2. Short explanation of each service

| Service | Role in this architecture | Why it is here |
| --- | --- | --- |
| **VPC** (`10.0.0.0/16`) | Isolated virtual network spanning 2 AZs | Foundation for all resources; public/private separation |
| **Subnets** (2 public, 2 private) | Public subnets hold ALB + NAT gateways; private subnets hold EC2 + RDS | EC2 and DB are never directly reachable from the internet |
| **Internet Gateway (IGW)** | Lets public subnets talk to the internet | Required for users to reach the ALB and for NAT egress |
| **NAT Gateway** (1 per AZ, with EIP) | Outbound-only internet for private EC2 (OS updates, PHP packages, SSM) | Private instances stay inbound-private but can download patches |
| **Route Tables** | Public `0.0.0.0/0 → IGW`; private `0.0.0.0/0 → NAT Gateway (same AZ)` | Keeps each AZ self-contained during a single-AZ failure |
| **S3 Gateway VPC Endpoint** | Private routing from VPC to S3 | Uploads never traverse the internet or NAT; no NAT data charges for S3 |
| **Security Groups** | Stateful virtual firewalls: `sg-alb → sg-app → sg-rds` | Only ALB can reach EC2 on :80; only EC2 can reach RDS on :3306 |
| **Application Load Balancer (ALB)** | Distributes HTTP traffic across healthy EC2 instances across both AZs | High availability; removes unhealthy instances automatically via `/health.php` |
| **Launch Template** | Immutable EC2 configuration (AMI, instance type, user data, IAM profile, SG) | Guarantees every scaled-out instance is identical |
| **Auto Scaling Group (ASG)** | Maintains 2 instances, scales to 4 on CPU, replaces failed instances | Elastic capacity + self-healing |
| **EC2 (Amazon Linux 2023 + Apache + PHP 8)** | Runs the student CRUD app | Compute layer in private subnets |
| **IAM Instance Role / Profile** | Grants EC2 least-privilege access to the S3 bucket and SSM Parameter Store | **No access keys in code or on disk**; credentials rotate automatically |
| **RDS MySQL Multi-AZ** | Primary + synchronous standby in a second AZ | Automatic failover (~60–120 s) with no data loss |
| **DB Subnet Group** | Tells RDS which private subnets to use across 2 AZs | Required for Multi-AZ deployment |
| **S3 Bucket** | Stores uploaded student photos | Durable, scalable object storage, decoupled from EC2 |
| **SSM Parameter Store** | Stores DB credentials (SecureString) | No passwords hardcoded in PHP or user data |
| **CloudWatch** | Metrics, logs, alarms | Drives scaling policy and operational visibility |

## 3. Traffic flow (normal operation)

1. User requests `http://<ALB-DNS>/` → IGW → **ALB** in public subnets.
2. ALB forwards to a healthy EC2 on port 80 (`sg-alb` → `sg-app`), round-robin across AZs.
3. PHP connects to RDS MySQL on port 3306 (`sg-app` → `sg-rds`), reading/writing `students` and `sessions`.
4. File upload goes from PHP directly to **S3 over the VPC endpoint** using the temporary credentials from the EC2 IAM role.
5. PHP sessions are written to the `sessions` table in MySQL, so switching instances (or an ASG scale-out/replacement) never logs the user out.

## 4. Design decisions worth knowing

- **Two NAT gateways (one per AZ)** instead of one: if `ap-south-1a` fails, instances in `ap-south-1b` still have outbound internet through NAT2. Using one NAT would create a single point of failure.
- **AZ-local private routes:** Private subnet 1 routes to NAT1; private subnet 2 routes to NAT2. No cross-AZ dependency for egress.
- **S3 Gateway Endpoint:** Free, and keeps large image uploads off the NAT gateways.
- **Sessions in the database:** With multiple EC2 instances, local file sessions (`/var/lib/php/session`) would break as soon as the ALB sends the next request to a different instance. A shared `sessions` table solves this and survives failover.
- **Security group chaining:** `sg-app` references `sg-alb` as a source rather than a CIDR, so only actual ALB traffic is accepted; `sg-rds` references `sg-app` as its source. No `0.0.0.0/0` inbound rules on EC2 or RDS.

## 5. IP addressing plan

| Subnet | CIDR | AZ | Type | Purpose |
| --- | --- | --- | --- | --- |
| `public-1a` | `10.0.1.0/24` | `ap-south-1a` | Public | ALB, NAT Gateway 1 |
| `public-1b` | `10.0.2.0/24` | `ap-south-1b` | Public | ALB, NAT Gateway 2 |
| `private-1a` | `10.0.11.0/24` | `ap-south-1a` | Private | EC2 #1, RDS Primary |
| `private-1b` | `10.0.12.0/24` | `ap-south-1b` | Private | EC2 #2–4, RDS Standby |

> **Note on AZ names:** AWS maps physical AZ letters differently per account. Console steps ask you to pick any two AZs; wherever this guide says `ap-south-1a` / `ap-south-1b`, substitute the two AZs shown in your console and keep each public/private pair in the **same** AZ.
