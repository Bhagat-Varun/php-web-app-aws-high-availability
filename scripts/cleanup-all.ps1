<#
.SYNOPSIS
  Deletes all resources created by the Phase 1-4 CloudFormation stacks
  in the correct reverse dependency order, plus the SSM SecureString and
  the S3 bucket (including object versions).
.PARAMETER Region
  AWS region (default: ap-south-1)
.PARAMETER Force
  Skip the interactive confirmation prompt
#>
param(
    [string]$Region = 'ap-south-1',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$prefix = 'php-student-app'
$stacks = @("$prefix-phase4", "$prefix-phase3", "$prefix-phase2", "$prefix-phase1")

if (-not $Force.IsPresent) {
    $answer = Read-Host "Delete stacks $($stacks -join ', ') and the S3 bucket in $Region? (yes/no)"
    if ($answer -ne 'yes') { Write-Host 'Aborted.'; return }
}

# Capture bucket name before deleting Phase 2 stack
$bucket = $null
try {
    $o2 = aws cloudformation describe-stacks --stack-name "$prefix-phase2" --region $Region --query 'Stacks[0].Outputs' --output json | ConvertFrom-Json
    $bucket = (@($o2 | Where-Object { $_.OutputKey -eq 'BucketName' })[0]).OutputValue
} catch {}

foreach ($stack in $stacks) {
    $status = aws cloudformation describe-stacks --stack-name $stack --region $Region --query 'Stacks[0].StackStatus' --output text 2>$null
    if ($LASTEXITCODE -eq 0 -and $status -ne 'DELETE_COMPLETE') {
        Write-Host "Deleting stack $stack ($status)..." -ForegroundColor Yellow
        aws cloudformation delete-stack --stack-name $stack --region $Region
        aws cloudformation wait stack-delete-complete --stack-name $stack --region $Region
        if ($LASTEXITCODE -ne 0) { throw "Stack $stack did not delete cleanly" }
        Write-Host "Deleted $stack" -ForegroundColor Green
    }
}

# SecureString parameter is created outside CloudFormation
aws ssm delete-parameter --name /php-student-app/db/password --region $Region 2>$null

# CloudFormation deletes empty buckets; clean up any leftover versions/objects
if ($bucket) {
    $exists = aws s3api head-bucket --bucket $bucket --region $Region 2>$null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Emptying remaining objects in $bucket..." -ForegroundColor Yellow
        aws s3 rb "s3://$bucket" --force --region $Region
    }
}

Write-Host 'Cleanup finished. Verify with docs/07-errors-cost-cleanup.md.' -ForegroundColor Cyan
