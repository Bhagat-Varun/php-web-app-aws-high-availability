# Phase 4 — Console Setup: Application Load Balancer & Health Checks

**Prerequisites:** Phases 1–3. **Region:** `ap-south-1`
**Estimated time:** 15–20 minutes
**Cost:** ALB ≈ $0.0225/hr (~$16/month) + LCU usage (~$3–8/month for light traffic)

---

## Step 1 — Create the Target Group (before the ALB)

1. **EC2 → Load Balancing → Target Groups → Create target group**.
2. **Choose a target type:** **Instances**
3. **Basic configuration:**
   - **Target group name:** `php-app-tg`
   - **Protocol:** `HTTP` · **Port:** `80`
   - **IP address type:** IPv4
   - **VPC:** `php-app-vpc`
4. **Health checks:**
   - **Health check protocol:** HTTP
   - **Health check path:** **`/health.php`** ← checks both PHP and the RDS connection
   - **Health check port:** Traffic port (80)
   - **Healthy threshold:** `2` · **Unhealthy threshold:** `3`
   - **Interval:** `15` seconds · **Timeout:** `5` seconds
   - **Success codes:** `200`
5. **Advanced health check settings → Attributes:**
   - **Deregistration delay:** `30` seconds
   - **Stickiness:** **Off** ← important! We want to prove DB-backed sessions work without sticky cookies
6. Click **Next**, skip registering targets for now (the ASG registers them automatically), then **Create target group**.

> Why `/health.php` and not `/`? The root page writes a session row on every probe; `/health.php` runs a lightweight `SELECT 1` against RDS and returns JSON with the instance ID and AZ, without creating sessions. If RDS is unreachable it returns `503`, so the ALB stops sending traffic to that instance.

---

## Step 2 — Create the Application Load Balancer

1. **EC2 → Load Balancing → Load Balancers → Create load balancer → Application Load Balancer → Create**.
2. **Basic configuration:**
   - **Load balancer name:** `php-app-alb`
   - **Scheme:** **Internet-facing**
   - **IP address type:** IPv4
3. **Network mapping:**
   - **VPC:** `php-app-vpc`
   - **Mappings:** select **both public subnets** `public-1a` and `public-1b` (one per AZ)
4. **Security groups:**
   - Remove the default group and select **`sg-alb`** only (`HTTP :80 from 0.0.0.0/0`)
5. **Listeners and routing:**
   - **Protocol:** `HTTP` · **Port:** `80`
   - **Default action:** **Forward to** `php-app-tg`
6. **Attributes:** leave default idle timeout `60` seconds (enable HTTP/2 if available).
7. **Tags:** `Name=php-app-alb`, `Project=php-student-app`, `Environment=prod`.
8. Click **Create load balancer** and wait for state **Active**. Copy its **DNS name** (`php-app-alb-XXXX.ap-south-1.elb.amazonaws.com`).

---

## Step 3 — Attach the Target Group to the Auto Scaling Group

1. **EC2 → Auto Scaling Groups → `php-app-asg` → Edit** (or **Details → Edit**).
2. Under **Load balancing**:
   - Check **Receive traffic from one or more load balancers**
   - **Target groups:** select `php-app-tg`
   - **Health checks:** check **ELB** (in addition to EC2), **Health check grace period:** `240` seconds
3. Click **Update** (or **Save**).

> Within ~30–60 seconds both instances should appear in **Target Groups → `php-app-tg` → Targets** with status **healthy**. The ALB now removes any instance whose `/health.php` stops returning 200.

**Quick alternative (CLI):**
```powershell
aws autoscaling update-auto-scaling-group --auto-scaling-group-name php-app-asg `
  --target-group-arns "<target-group-arn>" --health-check-type ELB --health-check-grace-period 240 `
  --region ap-south-1
```

---

## Step 4 — Verify Phase 4

1. Open **`http://<ALB-DNS-NAME>/`** in a browser → you should see the **Sign in** page with an **Instance ID** and **AZ** badge.
2. Log in with `admin` / `Student@123` (or your `/php-student-app/app/admin-password` value), create a student with a photo, and verify the photo displays.
3. Refresh several times (hard refresh / new tab) → the **Instance ID** changes between the two AZs while you **stay logged in**. That is the ALB distributing requests + DB-backed sessions working together.
4. Open **`http://<ALB-DNS-NAME>/health.php`** repeatedly → JSON shows alternating instance IDs/AZs.
5. **Target Groups → `php-app-tg` → Targets:** 2 healthy targets.

Automated verification: `powershell -ExecutionPolicy Bypass -File tests\phase4-verify.ps1`

---

**✅ Phase 4 complete.** Next: **Phase 5 — Tests for load balancing, auto scaling (CPU), RDS Multi-AZ failover, and session persistence.** Reply **"continue"** when ready.
