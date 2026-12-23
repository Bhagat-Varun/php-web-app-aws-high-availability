<#
.SYNOPSIS
  Uploads the PHP application bundle and schema to the private S3 bucket,
  then renders the EC2 user data script for the Launch Template.
.DESCRIPTION
  Run this after Phase 2 has created the bucket and Phase 3 has added the
  app/* read permission to the IAM role (see docs/04-launch-template-asg.md).
#>
param(
    [Parameter(Mandatory = $true)][string]$Bucket,
    [string]$Region = 'ap-south-1',
    [string]$ParameterPrefix = '/php-student-app'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

aws s3 cp (Join-Path $root 'app') "s3://$Bucket/app/" --recursive --region $Region
if ($LASTEXITCODE -ne 0) { throw 'Failed to upload app/ to S3' }
aws s3 cp (Join-Path $root 'db/schema.sql') "s3://$Bucket/db/schema.sql" --region $Region
if ($LASTEXITCODE -ne 0) { throw 'Failed to upload schema.sql to S3' }

& (Join-Path $PSScriptRoot 'render-user-data.ps1') -Region $Region -Bucket $Bucket -ParameterPrefix $ParameterPrefix
aws s3 cp (Join-Path $PSScriptRoot 'user-data.sh') "s3://$Bucket/scripts/user-data.sh" --region $Region
if ($LASTEXITCODE -ne 0) { throw 'Failed to upload rendered user-data.sh to S3' }
aws s3 cp (Join-Path $root 'tests/smoke-test.sh') "s3://$Bucket/scripts/smoke-test.sh" --region $Region
if ($LASTEXITCODE -ne 0) { throw 'Failed to upload smoke-test.sh to S3' }
