# Phase 5 — Tests: Load Balancing, Auto Scaling, Failover & Sessions

**Prerequisites:** Phases 1–4 deployed and healthy.
**Region:** `ap-south-1`
**Automated runner:** `powershell -ExecutionPolicy Bypass -File tests\phase5-run-all.ps1` (all four tests)
**Cost warning:** The scale-out test briefly runs a 3rd EC2 instance (~$0.01/hr); the failover test causes a ~60–120 s database interruption. Do not run during production hours.

---

## Test 1 — Load balancing across 2 AZs

**Console way:** Open `http://<ALB-DNS>/health.php` and refresh 8–10 times. The JSON `instance_id` and `az` alternate between the two instances/AZs.

**CLI way:**
```powershell
$url = (aws cloudformation describe-stacks --stack-name php-student-app-phase4 --region ap-south-1 `
  --query "Stacks[0].Outputs[?OutputKey=='ALBUrl'].OutputValue" --output text)
1..10 | ForEach-Object { (Invoke-RestMethod "$url/health.php").instance_id }
```
**Expected:** two different instance IDs (one per AZ), zero errors.

---

## Test 2 — Session persistence with ALB stickiness OFF

1. Confirm **Target Groups → `php-app-tg` → Attributes → Stickiness = Off**.
2. Log in once at `http://<ALB-DNS>/` as `admin` / `Student@123` (save the `PHPSESSID` cookie).
3. Send 8 requests with the **same cookie** (browser refresh is enough) and observe the **Instance ID** badge in the header.
4. **Expected:** Instance ID changes between requests, yet you **remain logged in**.
5. Verify in MySQL: `SELECT id, last_activity FROM sessions;` shows one row for your `PHPSESSID`.

*Why it works:* `DbSessionHandler` reads/writes the `sessions` table in the shared RDS MySQL database every request, so any instance can resume the session.

---

## Test 3 — Auto Scaling on CPU (scale 2 → 3/4 → 2)

**Console way:**
1. **EC2 → Auto Scaling Groups → `php-app-asg` → Monitoring:** watch **Average CPU Utilization** and **Desired Capacity**.
2. Use **Systems Manager → Session Manager** to open both instances and run a CPU load:
   ```bash
   for i in $(seq 1 $(nproc)); do while :; do :; done & done
   ```
3. Wait 3–6 minutes: target tracking (60% CPU) launches a 3rd instance (up to max 4). Confirm **Instances** tab shows a new instance and **Activity history** shows a scale-out event.
4. Stop the load on the original instances:
   ```bash
   pkill -f 'while :; do :; done'
   ```
5. After the target-tracking evaluation and cooldown window (~10–15 min), ASG scales back in to **desired = 2**.

**Automated way:** `tests\phase5-run-all.ps1 -RunAutoScaling` uploads `tests/load-generator.sh` to S3, runs `start` on all instances via SSM Run Command, polls desired capacity until ≥3, then runs `stop` and polls scale-in back to 2.

---

## Test 4 — EC2 self-healing (terminate an instance)

1. Note both instance IDs in **EC2 → Instances** (`php-app-instance`).
2. **Auto Scaling Groups → `php-app-asg` → Instances → select one → Instance management → Terminate instance** (with * decrement desired capacity **unchecked**).
3. **Expected sequence:**
   - ALB health check on `/health.php` fails (3 × 15 s) → target marked **unhealthy**, traffic goes only to the surviving instance.
   - ASG detects EC2/ELB health failure and launches a **replacement in the same AZ** within ~2 minutes.
   - New instance's user data installs Apache/PHP, fetches config from SSM, applies the schema, and passes `/health.php`.
   - Target group returns to **2 healthy targets**; no manual intervention.
4. Refresh the app in the browser: still logged in (sessions live in RDS).

---

## Test 5 — RDS Multi-AZ failover

1. **RDS → Databases → `php-student-db` → Actions → Failover** (or CLI: `aws rds reboot-db-instance --db-instance-identifier php-student-db --force-failover --region ap-south-1`).
2. Watch **Availability & durability → Multi-AZ failover in progress**. AWS promotes the standby in the other AZ and updates the DNS endpoint (usually **60–120 seconds**).
3. During failover, requests may briefly return `503` on `/health.php` and the ALB will temporarily route to targets that reconnect; PHP opens a fresh PDO connection per request, so **no code change or restart is required**.
4. After failover completes:
   - `curl http://<ALB-DNS>/health.php` returns `{"status":"ok","db":"ok"}`.
   - Existing `PHPSESSID` cookies still work because sessions are in the promoted database.
   - No student records are lost (synchronous replication).
5. Confirm in **RDS → Logs & events** that failover finished and the new primary is in the other AZ.

---

## Test 6 — Security group verification (negative test)

Confirm that direct access is denied:
- From your local machine: `curl http://<EC2-PRIVATE-IP>/` → **times out** (no public IP, `sg-app` allows only `sg-alb`).
- From your local machine: `mysql -h <RDS-ENDPOINT> -u phpadmin -p` → **times out** (`sg-rds` allows only `sg-app`).
- Only `http://<ALB-DNS>/` responds from the internet.

---

**✅ Phase 5 complete.** Next: **Phase 6 — Common errors & fixes, cost estimate, full cleanup procedure, project report and likely interview questions.**
