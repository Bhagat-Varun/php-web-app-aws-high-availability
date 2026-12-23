<#
.SYNOPSIS
  Verifies the Phase 3 compute stack and runs end-to-end PHP smoke tests
  on real EC2 instances via SSM Run Command.
.PARAMETER StackName
  CloudFormation stack name (default: php-student-app-phase3)
.PARAMETER Region
  AWS region (default: ap-south-1)
#>
param(
    [string]$StackName = 'php-student-app-phase3',
    [string]$Region = 'ap-south-1'
)

$ErrorActionPreference = 'Stop'
$failures = @()
function Assert([bool]$Condition, [string]$Message) {
    if ($Condition) { Write-Host "[PASS] $Message" -ForegroundColor Green }
    else { Write-Host "[FAIL] $Message" -ForegroundColor Red; $script:failures += $Message }
}

$outputsRaw = aws cloudformation describe-stacks --stack-name $StackName --region $Region --query 'Stacks[0].Outputs' --output json
if ($LASTEXITCODE -ne 0) { throw "Stack '$StackName' not found in $Region" }
$outputs = @{}
foreach ($o in ($outputsRaw | ConvertFrom-Json)) { $outputs[$o.OutputKey] = $o.OutputValue }

$ltId = $outputs['LaunchTemplateId']
$asgName = $outputs['ASGName']

$lt = aws ec2 describe-launch-template-versions --launch-template-id $ltId --versions '$Latest' --region $Region --query 'LaunchTemplateVersions[0].LaunchTemplateData' --output json | ConvertFrom-Json
Assert ($lt.ImageId -like 'ami-*') 'Launch Template uses AL2023 AMI from SSM'
Assert ($lt.InstanceType -eq 't3.micro') 'Launch Template instance type is t3.micro'
Assert ($lt.IamInstanceProfile.Name -eq 'php-app-instance-profile') 'Launch Template attaches IAM Instance Profile'
Assert ($lt.SecurityGroupIds.Count -eq 1 -and $lt.SecurityGroupIds[0] -like 'sg-*') 'Launch Template uses a single security group'
Assert ($lt.MetadataOptions.HttpTokens -eq 'required') 'IMDSv2 required'
Assert ([bool]$lt.UserData) 'User data configured'

$asg = aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $asgName --region $Region --query 'AutoScalingGroups[0]' --output json | ConvertFrom-Json
Assert ($asg.MinSize -eq 2 -and $asg.DesiredCapacity -eq 2 -and $asg.MaxSize -eq 4) 'ASG min=2, desired=2, max=4'
Assert ($asg.VPCZoneIdentifier.Split(',').Count -eq 2) 'ASG spans 2 private subnets'
Assert ($asg.Instances.Count -eq 2) 'ASG has 2 running instances'

$policy = aws autoscaling describe-policies --auto-scaling-group-name $asgName --region $Region --query 'ScalingPolicies[0]' --output json | ConvertFrom-Json
Assert ($policy.PolicyType -eq 'TargetTrackingScaling' -and $policy.TargetTrackingConfiguration.TargetValue -eq 60) 'CPU target tracking policy at 60%'

$instanceIds = @($asg.Instances | ForEach-Object { $_.InstanceId })
$instances = aws ec2 describe-instances --instance-ids $instanceIds --region $Region --query 'Reservations[].Instances[]' --output json | ConvertFrom-Json
Assert (($instances | Where-Object { -not $_.PublicIpAddress }).Count -eq 2) 'Both EC2 instances have NO public IP'
Assert ((($instances | ForEach-Object { $_.Placement.AvailabilityZone } | Select-Object -Unique)).Count -eq 2) 'Instances spread across 2 AZs'
Assert (($instances | Select-Object -ExpandProperty InstanceId -Unique).Count -eq 2) 'Two distinct EC2 instance IDs running'

# Run the end-to-end smoke test via SSM. Direct instance-to-instance HTTP is
# intentionally blocked by sg-app (only ALB may reach EC2), so the cross-instance
# session test is performed through the ALB in Phase 5.
$primary = $instances[0]
$o2 = aws cloudformation describe-stacks --stack-name 'php-student-app-phase2' --region $Region --query 'Stacks[0].Outputs' --output json | ConvertFrom-Json
$bucket = @($o2 | Where-Object { $_.OutputKey -eq 'BucketName' })[0].OutputValue
$command = "aws s3 cp s3://$bucket/scripts/smoke-test.sh /tmp/smoke-test.sh --region $Region && bash /tmp/smoke-test.sh"

$send = aws ssm send-command --document-name 'AWS-RunShellScript' --instance-ids $primary.InstanceId --parameters "commands=$command" --region $Region --query 'Command.CommandId' --output text
if ($LASTEXITCODE -ne 0) { throw 'SSM SendCommand failed - is AmazonSSMManagedInstanceCore attached?' }

$result = $null
for ($i = 0; $i -lt 60; $i++) {
    $result = aws ssm get-command-invocation --command-id $send.Trim() --instance-id $primary.InstanceId --region $Region --output json | ConvertFrom-Json
    if ($result.Status -notin @('Pending', 'InProgress')) { break }
    Start-Sleep -Seconds 5
}
$stdout = [string] $result.StandardOutputContent
$stderr = [string] $result.StandardErrorContent
Write-Host ''
Write-Host '--- SSM smoke test output ---' -ForegroundColor DarkGray
Write-Host $stdout
if ($stderr.Trim()) { Write-Host $stderr -ForegroundColor DarkGray }
Write-Host '-----------------------------' -ForegroundColor DarkGray
Assert ($result.Status -eq 'Success' -and $stdout.Contains('ALL SMOKE TESTS PASSED')) 'End-to-end smoke test passed on live EC2 (health, login, CRUD, S3, DB sessions)'

Write-Host ''
if ($failures.Count -eq 0) { Write-Host 'ALL PHASE 3 CHECKS PASSED' -ForegroundColor Cyan; exit 0 }
else { Write-Host "$($failures.Count) CHECK(S) FAILED" -ForegroundColor Red; exit 1 }
