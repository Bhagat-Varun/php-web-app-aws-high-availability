<#
.SYNOPSIS
  Renders scripts/user-data.sh.tpl into a ready-to-paste EC2 user data script.
.DESCRIPTION
  Substitutes region, bucket and SSM prefix. Writes scripts/user-data.sh and
  scripts/user-data.base64.txt (for CloudFormation Launch Template UserData).
  Contains NO secrets - all credentials are fetched at boot from SSM via IAM role.
#>
param(
    [string]$Region = 'ap-south-1',
    [Parameter(Mandatory = $true)][string]$Bucket,
    [string]$ParameterPrefix = '/php-student-app'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$template = Get-Content -Raw (Join-Path $PSScriptRoot 'user-data.sh.tpl')
$rendered = $template.Replace('{{REGION}}', $Region).Replace('{{BUCKET}}', $Bucket).Replace('{{PARAM_PREFIX}}', $ParameterPrefix)

$outSh = Join-Path $PSScriptRoot 'user-data.sh'
$outB64 = Join-Path $PSScriptRoot 'user-data.base64.txt'
[System.IO.File]::WriteAllText($outSh, $rendered, (New-Object System.Text.UTF8Encoding($false)))
$bytes = [System.Text.Encoding]::UTF8.GetBytes($rendered)
[System.IO.File]::WriteAllText($outB64, [Convert]::ToBase64String($bytes))

Write-Host "Rendered: $outSh" -ForegroundColor Green
Write-Host "Base64:   $outB64" -ForegroundColor Green
