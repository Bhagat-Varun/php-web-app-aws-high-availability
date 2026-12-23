# Phase 1 — Console Setup: VPC, Subnets, Routing & Security Groups

**Region:** `ap-south-1` (Mumbai) · **AZs:** `ap-south-1a` and `ap-south-1b`
**Estimated time:** 20–30 minutes · **Cost of this phase:** NAT Gateways ≈ $0.045/hr each (~$66/month for two); all other VPC resources are free.

> Beginner tip: Tag **every** resource with `Project=php-student-app` and `Environment=prod`. In Phase 6 you can find and delete everything in seconds using these tags.

---

## Step 0 — Prerequisites

1. Sign in to the AWS Management Console and select **ap-south-1 (Mumbai)** in the top-right region selector. **Every step below assumes this region.**
2. Make sure your IAM user/role has permission to create VPC, EC2, RDS, S3, IAM and CloudWatch resources (e.g. `AdministratorAccess` for learning, or scoped policies in production).
3. Confirm which two AZs your account has: open **EC2 → Dashboard → Availability Zones** and note the first two (for example `ap-south-1a` and `ap-south-1b`). Substitute your two AZs everywhere below; keep each public/private pair in the **same** AZ.

---

## Step 1 — Create the VPC

1. Open **VPC → Your VPCs → Create VPC**.
2. Choose **VPC only** (we will create subnets explicitly so we control every CIDR and AZ).
3. Settings:
   - **Name tag:** `php-app-vpc`
   - **IPv4 CIDR block:** `10.0.0.0/16`
   - **IPv6 CIDR block:** No IPv6 CIDR block
   - **Tenancy:** Default
4. Click **Create VPC**.
5. Select `php-app-vpc` → **Actions → Edit VPC settings** → enable **DNS hostnames** (and confirm **DNS resolution** is enabled) → **Save**.
   - *Why:* RDS endpoint DNS and private EC2 hostname resolution require this.

---

## Step 2 — Create 4 Subnets

Open **VPC → Subnets → Create subnet**, select `php-app-vpc`, and create the first subnet. Then use **Actions → Create subnet** (or repeat Create subnet) for the remaining three.

| # | Name tag | AZ | IPv4 CIDR | Auto-assign public IPv4 |
| --- | --- | --- | --- | --- |
| 1 | `public-1a` | `ap-south-1a` | `10.0.1.0/24` | **Enable** |
| 2 | `public-1b` | `ap-south-1b` | `10.0.2.0/24` | **Enable** |
| 3 | `private-1a` | `ap-south-1a` | `10.0.11.0/24` | Disable (default) |
| 4 | `private-1b` | `ap-south-1b` | `10.0.12.0/24` | Disable (default) |

**How to enable auto-assign public IPv4:** after creating `public-1a` and `public-1b`, select each → **Actions → Edit subnet settings** → check **Enable auto-assign public IPv4 address** → **Save**.
*Why:* The ALB and NAT Gateways need public IPs; private subnets must never get them.

Add `Project=php-student-app`, `Environment=prod` tags to all four.

---

## Step 3 — Create and Attach the Internet Gateway

1. **VPC → Internet Gateways → Create internet gateway**.
2. **Name tag:** `php-app-igw` → **Create internet gateway**.
3. With `php-app-igw` selected: **Actions → Attach to VPC** → choose `php-app-vpc` → **Attach**.

---

## Step 4 — Create 2 NAT Gateways (one per AZ)

For each NAT Gateway a public Elastic IP is required.

1. **VPC → Elastic IP addresses → Allocate Elastic IP address**.
   - Network border group: `ap-south-1` (default) → **Allocate**.
   - Name tag: `eip-nat-1a`.
2. **VPC → NAT Gateways → Create NAT gateway**:
   - **Name:** `nat-1a`
   - **Subnet:** `public-1a`
   - **Connectivity type:** Public
   - **Elastic IP allocation ID:** select `eip-nat-1a`
   - Click **Create NAT gateway**.
3. Repeat: allocate `eip-nat-1b`, then create `nat-1b` in `public-1b` with `eip-nat-1b`.

> Wait until both show **Available** before continuing. *Why two?* Each AZ's private subnet keeps outbound internet if the other AZ fails.

---

## Step 5 — Create and Associate Route Tables

### 5a. Public route table (shared by both public subnets)
1. **VPC → Route Tables → Create route table**:
   - **Name:** `rt-public`
   - **VPC:** `php-app-vpc` → **Create route table**
2. Select `rt-public` → **Routes → Edit routes → Add route**:
   - **Destination:** `0.0.0.0/0` · **Target:** Internet Gateway → `php-app-igw` → **Save changes**
3. **Subnet associations → Edit subnet associations** → check `public-1a` and `public-1b` → **Save associations**.

### 5b. Private route table for AZ 1a
1. Create route table `rt-private-1a` in `php-app-vpc`.
2. **Routes → Edit routes → Add route**: `0.0.0.0/0` → **NAT Gateway** → `nat-1a` → **Save changes**.
3. **Subnet associations** → select `private-1a` → **Save associations**.

### 5c. Private route table for AZ 1b
1. Create route table `rt-private-1b` in `php-app-vpc`.
2. **Routes → Edit routes → Add route**: `0.0.0.0/0` → **NAT Gateway** → `nat-1b` → **Save changes**.
3. **Subnet associations** → select `private-1b` → **Save associations**.

> Verify the main route table has **no** `0.0.0.0/0` route, so any subnet accidentally left unassociated stays private.

---

## Step 6 — Create the S3 Gateway VPC Endpoint

Lets private EC2 talk to S3 without going through a NAT Gateway or the internet.

1. **VPC → Endpoints → Create endpoint**.
2. Settings:
   - **Service category:** AWS services
   - **Service name:** search `s3` and pick **`com.amazonaws.ap-south-1.s3` (Gateway)**
   - **VPC:** `php-app-vpc`
   - **Route tables:** check `rt-private-1a`, `rt-private-1b`, and `rt-public`
   - **Policy:** Full access (we restrict access with the IAM role in Phase 2)
3. Add tag `Name=s3-gateway-endpoint` → **Create endpoint**.
4. Wait for state **Available**. You will see a new route to the S3 prefix list (`pl-...`) on each chosen route table.

---

## Step 7 — Create Security Groups (in this exact order)

**VPC → Security Groups → Create security group**. Always choose `php-app-vpc`.

### 7a. `sg-alb` — Application Load Balancer
- **Basic details:** `sg-alb`, description `Allow HTTP from internet to ALB`, VPC `php-app-vpc`
- **Inbound rules → Add rule:**
  | Type | Protocol | Port | Source | Description |
  | --- | --- | --- | --- | --- |
  | HTTP | TCP | 80 | `0.0.0.0/0` | Public web traffic |
- **Outbound rules:** keep the default **All traffic → 0.0.0.0/0** (ALB forwards to EC2; responses are stateful)
- **Create security group**

### 7b. `sg-app` — EC2 instances
- **Basic details:** `sg-app`, description `Allow ALB to EC2; EC2 to RDS and S3`, VPC `php-app-vpc`
- **Inbound rules → Add rule:**
  | Type | Protocol | Port | Source | Description |
  | --- | --- | --- | --- | --- |
  | HTTP | TCP | 80 | **`sg-alb`** (start typing `sg-` to pick the security group) | Only the ALB may reach Apache |
- **Outbound rules:** keep default **All traffic → 0.0.0.0/0** for now (Phase 2 tightens this to `3306 → sg-rds` and HTTPS to the S3 endpoint / AWS APIs), or set explicitly:
  | Type | Port | Destination |
  | --- | --- | --- |
  | Custom TCP | 3306 | `sg-rds` *(add after 7c)* |
  | HTTPS | 443 | `0.0.0.0/0` *(S3 endpoint, SSM, OS updates via NAT)* |
- **Create security group**

### 7c. `sg-rds` — RDS MySQL
- **Basic details:** `sg-rds`, description `Allow only EC2 to MySQL`, VPC `php-app-vpc`
- **Inbound rules → Add rule:**
  | Type | Protocol | Port | Source | Description |
  | --- | --- | --- | --- | --- |
  | MySQL/Aurora | TCP | 3306 | **`sg-app`** | Only application servers |
- **Outbound rules:** **Remove** the default "All traffic" rule (stateful responses to EC2 are still allowed).
- **Create security group**

Finally, if you set explicit outbound rules on `sg-app`, add `3306 → sg-rds` now by editing `sg-app` outbound rules.

**Resulting allowed paths:**
```
0.0.0.0/0 ──:80──► sg-alb ──:80──► sg-app ──:3306──► sg-rds
                                    └──:443──► S3 endpoint / SSM / NAT
```
No security group has an inbound rule allowing direct internet access to EC2 or RDS.

---

## Step 8 — Verify Phase 1

### Console checks
1. **VPC → Your VPCs:** `php-app-vpc` has DNS hostnames **Enabled**.
2. **VPC → Subnets:** 4 subnets, correct CIDRs, two distinct AZs, only `public-1a`/`public-1b` have "Auto-assign public IPv4" = Yes.
3. **VPC → Route Tables:**
   - `rt-public`: `0.0.0.0/0 → igw-...`, associated with both public subnets.
   - `rt-private-1a`: `0.0.0.0/0 → nat-...` (NAT in `public-1a`), associated with `private-1a`, plus `pl-... → s3-gateway-endpoint`.
   - `rt-private-1b`: `0.0.0.0/0 → nat-...` (NAT in `public-1b`), associated with `private-1b`, plus `pl-... → s3-gateway-endpoint`.
4. **VPC → Endpoints:** `s3-gateway-endpoint` state **Available**.
5. **VPC → Security Groups:** inbound rules exactly as in Step 7.

### Optional CLI check
```powershell
aws ec2 describe-subnets --filters "Name=vpc-id,Values=<your-vpc-id>" `
  --query "Subnets[*].[SubnetId,AvailabilityZone,CidrBlock,MapPublicIpOnLaunch]" --output table
aws ec2 describe-route-tables --filters "Name=vpc-id,Values=<your-vpc-id>" `
  --query "RouteTables[*].[RouteTableId,Routes[?DestinationCidrBlock=='0.0.0.0/0'].GatewayId,Routes[?DestinationCidrBlock=='0.0.0.0/0'].NatGatewayId]" --output table
```

### Alternative: one-click deployment (what was used to verify this phase)
If you prefer not to click through Steps 1–7, deploy [`infra/phase1-vpc.yaml`](../infra/phase1-vpc.yaml) from **CloudFormation → Create stack → Upload a template file**. It creates the exact same resources with the exact same names and tags. To undo it, delete the stack (see Phase 6).

---

**✅ Phase 1 complete.** Next: **Phase 2 — RDS MySQL Multi-AZ, database schema, SSM secrets, IAM role and S3 bucket.** Tell me to continue when you are ready.
