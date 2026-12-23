<#
.SYNOPSIS
  Verifies the Phase 4 ALB stack and live HTTP traffic distribution /
  DB-backed session persistence through the load balancer.
#>
param(
    [string]$StackName = 'php-student-app-phase4',
    [string]$Region = 'ap-south-1'
)

$ErrorActionPreference = 'Stop'
$failures = @()
function Assert([bool]$Condition, [string]$Message) {
    if ($Condition) { Write-Host "[PASS] $Message" -ForegroundColor Green }
    else { Write-Host "[FAIL] $Message" -ForegroundColor Red; $script:failures += $Message }
}

$outRaw = aws cloudformation describe-stacks --stack-name $StackName --region $Region --query 'Stacks[0].Outputs' --output json
if ($LASTEXITCODE -ne 0) { throw "Stack '$StackName' not found in $Region" }
$outputs = @{}
foreach ($o in ($outRaw | ConvertFrom-Json)) { $outputs[$o.OutputKey] = $o.OutputValue }

$albArn = (aws elbv2 describe-load-balancers --names php-app-alb --region $Region --query 'LoadBalancers[0]' --output json | ConvertFrom-Json)
Assert ($albArn.Scheme -eq 'internet-facing' -and $albArn.Type -eq 'application') 'ALB is internet-facing application LB'
Assert ($albArn.AvailabilityZones.Count -eq 2) 'ALB spans 2 AZs'
Assert ($albArn.State.Code -eq 'active') 'ALB is active'

$listener = aws elbv2 describe-listeners --load-balancer-arn $albArn.LoadBalancerArn --region $Region --query 'Listeners[0]' --output json | ConvertFrom-Json
Assert ($listener.Port -eq 80 -and $listener.Protocol -eq 'HTTP' -and $listener.DefaultActions[0].Type -eq 'forward') 'HTTP :80 listener forwards to target group'

$tgArn = $outputs['TargetGroupArn']
$tg = aws elbv2 describe-target-groups --target-group-arns $tgArn --region $Region --query 'TargetGroups[0]' --output json | ConvertFrom-Json
Assert ($tg.HealthCheckPath -eq '/health.php' -and $tg.Matcher.HttpCode -eq '200') 'Target group health check uses /health.php expecting 200'
Assert ($tg.TargetType -eq 'instance' -and $tg.Port -eq 80) 'Target group uses instance targets on port 80'
$tgAttrs = aws elbv2 describe-target-group-attributes --target-group-arn $tgArn --region $Region --query 'Attributes' --output json | ConvertFrom-Json
$stickiness = @($tgAttrs | Where-Object { $_.Key -eq 'stickiness.enabled' })[0].Value
Assert ($stickiness -eq 'false') 'ALB stickiness disabled (sessions come from DB)'

$health = aws elbv2 describe-target-health --target-group-arn $tgArn --region $Region --query 'TargetHealthDescriptions' --output json | ConvertFrom-Json
Assert ($health.Count -eq 2 -and @($health | Where-Object { $_.TargetHealth.State -eq 'healthy' }).Count -eq 2) 'Both EC2 targets are healthy'

$asg = aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names php-app-asg --region $Region --query 'AutoScalingGroups[0]' --output json | ConvertFrom-Json
Assert ($asg.TargetGroupARNs -contains $tgArn -and $asg.HealthCheckType -eq 'ELB') 'ASG attached to target group with ELB health checks'

$url = $outputs['ALBUrl']
$ids = @()
for ($i = 0; $i -lt 8; $i++) {
    try {
        $r = Invoke-RestMethod -Uri "$url/health.php" -TimeoutSec 15
        if ($r.status -eq 'ok') { $ids += $r.instance_id }
    } catch {}
}
Assert ($ids.Count -eq 8) 'All 8 health requests through ALB returned HTTP 200'
Assert (($ids | Select-Object -Unique).Count -eq 2) 'ALB distributes traffic across both instances'

# Login once and reuse the same cookie across requests that hit different instances
$cookieFile = Join-Path $env:TEMP 'php-app-alb-cookies.txt'
Remove-Item -Force -ErrorAction SilentlyContinue $cookieFile
$page = (curl.exe -s --max-time 20 -c $cookieFile "$url/") -join "`n"
$token = [regex]::Match($page, 'name="csrf_token" value="([^"]+)"').Groups[1].Value
$adminPass = (aws ssm get-parameter --name /php-student-app/app/admin-password --region $Region --query 'Parameter.Value' --output text).Trim()
$login = (curl.exe -s --max-time 20 -b $cookieFile -c $cookieFile -X POST `
    --data-urlencode "csrf_token=$token" --data-urlencode 'action=login' `
    --data-urlencode 'username=admin' --data-urlencode "password=$adminPass" "$url/") -join "`n"
Assert ($login.Contains('Signed in as')) 'Login through ALB succeeded'

$seenIds = @()
$stayedLoggedIn = $true
for ($i = 0; $i -lt 8; $i++) {
    $resp = (curl.exe -s --max-time 20 -b $cookieFile "$url/") -join "`n"
    if (-not $resp.Contains('Signed in as')) { $stayedLoggedIn = $false }
    $m = [regex]::Match($resp, 'Instance <strong>([^<]+)</strong>')
    if ($m.Success) { $seenIds += $m.Groups[1].Value }
}
Assert ($stayedLoggedIn) 'Session persists across ALB requests with stickiness OFF'
Assert (($seenIds | Select-Object -Unique).Count -eq 2) 'Requests hit both instances while logged in (DB-backed session proven)'
Remove-Item -Force -ErrorAction SilentlyContinue $cookieFile

Write-Host ''
if ($failures.Count -eq 0) { Write-Host 'ALL PHASE 4 CHECKS PASSED' -ForegroundColor Cyan; exit 0 }
else { Write-Host "$($failures.Count) CHECK(S) FAILED" -ForegroundColor Red; exit 1 }
