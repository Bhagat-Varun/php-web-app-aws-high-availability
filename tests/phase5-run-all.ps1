<#
.SYNOPSIS
  Runs the Phase 5 resilience tests against the live stack in ap-south-1:
  load balancing, DB-backed sessions, CPU auto scaling, EC2 self-healing
  and RDS Multi-AZ failover.
.PARAMETER RunAutoScaling
  Generates CPU load on EC2 to trigger scale-out and scale-in (default: true).
.PARAMETER RunSelfHealing
  Terminates one ASG instance to verify automatic replacement (default: false).
.PARAMETER RunRDSFailover
  Triggers an RDS Multi-AZ failover (~60-120s interruption, default: false).
#>
param(
    [string]$Region = 'ap-south-1',
    [switch]$RunAutoScaling,
    [switch]$RunSelfHealing,
    [switch]$RunRDSFailover
)

$ErrorActionPreference = 'Stop'
$failures = @()
function Assert([bool]$Condition, [string]$Message) {
    if ($Condition) { Write-Host "[PASS] $Message" -ForegroundColor Green }
    else { Write-Host "[FAIL] $Message" -ForegroundColor Red; $script:failures += $Message }
}
function Get-Output([string]$Stack, [string]$Key) {
    $o = aws cloudformation describe-stacks --stack-name $Stack --region $Region --query 'Stacks[0].Outputs' --output json | ConvertFrom-Json
    return (@($o | Where-Object { $_.OutputKey -eq $Key })[0]).OutputValue
}
function Get-AsgIds {
    return (aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names php-app-asg --region $Region `
        --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId' --output text) -split '\s+' | Where-Object { $_ }
}
function Invoke-Ssm([string[]]$Ids, [string]$Command) {
    if (-not $Ids -or $Ids.Count -eq 0) { return }
    # Send per instance: a freshly launched instance not yet registered with SSM
    # would otherwise fail the entire batch with InvalidInstanceId.
    foreach ($id in $Ids) {
        $sid = ''
        for ($attempt = 0; $attempt -lt 12; $attempt++) {
            $sid = aws ssm send-command --document-name 'AWS-RunShellScript' --instance-ids $id `
                --parameters "commands=$Command" --region $Region --query 'Command.CommandId' --output text 2>$null
            if ($LASTEXITCODE -eq 0 -and $sid -match '^[a-f0-9-]+$') { break }
            Start-Sleep -Seconds 10
        }
        if ($sid -notmatch '^[a-f0-9-]+$') { Write-Host "[WARN] SSM command could not be sent to $id" -ForegroundColor Yellow; continue }
        for ($i = 0; $i -lt 30; $i++) {
            $r = aws ssm get-command-invocation --command-id $sid --instance-id $id --region $Region --output json 2>$null | ConvertFrom-Json
            if ($r -and $r.Status -notin @('Pending', 'InProgress')) { break }
            Start-Sleep -Seconds 3
        }
    }
}

$url = Get-Output 'php-student-app-phase4' 'ALBUrl'
$bucket = Get-Output 'php-student-app-phase2' 'BucketName'

Write-Host '=== TEST 1: Load balancing across 2 AZs ===' -ForegroundColor Cyan
$ids = @()
for ($i = 0; $i -lt 10; $i++) {
    try { $ids += ((curl.exe -s --max-time 15 "$url/health.php") | ConvertFrom-Json).instance_id } catch {}
}
Assert ($ids.Count -eq 10) '10/10 ALB health requests returned valid JSON'
Assert (($ids | Select-Object -Unique).Count -eq 2) 'Traffic distributed across 2 EC2 instances'

Write-Host '=== TEST 2: DB-backed session persistence (stickiness OFF) ===' -ForegroundColor Cyan
$cookieFile = Join-Path $env:TEMP 'php-app-phase5-cookies.txt'
Remove-Item -Force -ErrorAction SilentlyContinue $cookieFile
$page = (curl.exe -s --max-time 15 -c $cookieFile "$url/") -join "`n"
$token = [regex]::Match($page, 'name="csrf_token" value="([^"]+)"').Groups[1].Value
$adminPass = (aws ssm get-parameter --name /php-student-app/app/admin-password --region $Region --query 'Parameter.Value' --output text).Trim()
$login = (curl.exe -s --max-time 15 -b $cookieFile -c $cookieFile -X POST --data-urlencode "csrf_token=$token" `
    --data-urlencode 'action=login' --data-urlencode 'username=admin' --data-urlencode "password=$adminPass" "$url/") -join "`n"
Assert ($login.Contains('Signed in as')) 'Login through ALB succeeded'
$seen = @(); $stayed = $true
for ($i = 0; $i -lt 8; $i++) {
    $resp = (curl.exe -s --max-time 15 -b $cookieFile "$url/") -join "`n"
    if (-not $resp.Contains('Signed in as')) { $stayed = $false }
    $m = [regex]::Match($resp, 'Instance <strong>([^<]+)</strong>')
    if ($m.Success) { $seen += $m.Groups[1].Value }
}
Assert $stayed 'Session persists for all 8 requests with stickiness OFF'
Assert (($seen | Select-Object -Unique).Count -eq 2) 'Same session handled by both instances'
Remove-Item -Force -ErrorAction SilentlyContinue $cookieFile

if ($RunAutoScaling.IsPresent -or (-not $RunSelfHealing.IsPresent -and -not $RunRDSFailover.IsPresent)) {
    Write-Host '=== TEST 3: Auto Scaling (CPU 60% target, 2 -> 3+ -> 2) ===' -ForegroundColor Cyan
    aws s3 cp (Join-Path $PSScriptRoot 'load-generator.sh') "s3://$bucket/scripts/load-generator.sh" --region $Region | Out-Null
    $startCmd = "aws s3 cp s3://$bucket/scripts/load-generator.sh /tmp/load-generator.sh --region $Region && bash /tmp/load-generator.sh start"
    $stopCmd = 'bash /tmp/load-generator.sh stop'
    $initial = Get-AsgIds
    Invoke-Ssm $initial $startCmd
    $scaledOut = $false
    for ($i = 0; $i -lt 50; $i++) {
        $desired = [int](aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names php-app-asg --region $Region `
            --query 'AutoScalingGroups[0].DesiredCapacity' --output text)
        if ($desired -ge 3) { $scaledOut = $true; break }
        Start-Sleep -Seconds 10
    }
    try { Invoke-Ssm (Get-AsgIds) $stopCmd } catch {}
    # Stop burner on every instance (including any newly launched ones)
    Invoke-Ssm (Get-AsgIds) $stopCmd
    Assert $scaledOut 'ASG scaled out to >=3 instances under CPU load'

    # Scale-in uses a 300s evaluation/cooldown window; allow up to 20 minutes
    $scaledIn = $false
    for ($i = 0; $i -lt 120; $i++) {
        $desired = [int](aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names php-app-asg --region $Region `
            --query 'AutoScalingGroups[0].DesiredCapacity' --output text)
        if ($desired -eq 2) { $scaledIn = $true; break }
        Start-Sleep -Seconds 10
    }
    Assert $scaledIn 'ASG scaled back in to desired=2 when CPU dropped'
}

if ($RunSelfHealing.IsPresent) {
    Write-Host '=== TEST 4: EC2 self-healing after instance termination ===' -ForegroundColor Cyan
    $before = Get-AsgIds
    $victim = $before[0]
    aws autoscaling terminate-instance-in-auto-scaling-group --instance-id $victim --no-should-decrement-desired-capacity --region $Region | Out-Null
    $replaced = $false
    for ($i = 0; $i -lt 40; $i++) {
        $now = Get-AsgIds
        if ($now.Count -eq 2 -and ($now | Where-Object { $_ -ne $victim }).Count -eq 2) { $replaced = $true; break }
        Start-Sleep -Seconds 10
    }
    Assert $replaced "ASG replaced terminated instance $victim with a healthy instance"
    $tgArn = Get-Output 'php-student-app-phase4' 'TargetGroupArn'
    $th = aws elbv2 describe-target-health --target-group-arn $tgArn --region $Region --query 'TargetHealthDescriptions' --output json | ConvertFrom-Json
    Assert ((@($th | Where-Object { $_.TargetHealth.State -eq 'healthy' })).Count -eq 2) 'ALB target group back to 2 healthy targets'
}

if ($RunRDSFailover.IsPresent) {
    Write-Host '=== TEST 5: RDS Multi-AZ failover ===' -ForegroundColor Cyan
    aws rds reboot-db-instance --db-instance-identifier php-student-db --force-failover --region $Region | Out-Null
    $failedOver = $false
    for ($i = 0; $i -lt 50; $i++) {
        $st = aws rds describe-db-instances --db-instance-identifier php-student-db --region $Region `
            --query 'DBInstances[0].[DBInstanceStatus,MultiAZ]' --output text
        if ($st -like 'available*' -and $st -like '*True*') { $failedOver = $true; break }
        Start-Sleep -Seconds 10
    }
    Assert $failedOver 'RDS Multi-AZ primary promotion completed'
    $ok = $false
    for ($i = 0; $i -lt 30; $i++) {
        try {
            $h = (curl.exe -s --max-time 10 "$url/health.php") | ConvertFrom-Json
            if ($h.status -eq 'ok' -and $h.db -eq 'ok') { $ok = $true; break }
        } catch {}
        Start-Sleep -Seconds 5
    }
    Assert $ok 'Application health check recovered after RDS failover (no code change)'
}

Write-Host ''
if ($failures.Count -eq 0) { Write-Host 'ALL PHASE 5 TESTS PASSED' -ForegroundColor Cyan; exit 0 }
else { Write-Host "$($failures.Count) TEST(S) FAILED" -ForegroundColor Red; exit 1 }
