<#
.SYNOPSIS
  Stores the RDS master password in SSM Parameter Store as a SecureString.
.DESCRIPTION
  CloudFormation cannot create SecureString parameters, so this script (or the
  AWS Console: Systems Manager -> Parameter Store -> Create parameter) creates
  /php-student-app/db/password after the RDS instance is up.
  The password is never printed, logged, or written to disk.
.PARAMETER Password
  The RDS master password (same value used for the DBPassword template parameter).
.PARAMETER ParameterName
  Parameter name (default: /php-student-app/db/password)
.PARAMETER Region
  AWS region (default: ap-south-1)
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Password,
    [string]$ParameterName = '/php-student-app/db/password',
    [string]$Region = 'ap-south-1'
)

$ErrorActionPreference = 'Stop'
aws ssm put-parameter `
    --name $ParameterName `
    --value $Password `
    --type SecureString `
    --description 'RDS MySQL master password (encrypted with alias/aws/ssm)' `
    --overwrite `
    --region $Region

if ($LASTEXITCODE -ne 0) { throw 'Failed to store SecureString parameter' }
Write-Host "Stored SecureString parameter: $ParameterName" -ForegroundColor Green
