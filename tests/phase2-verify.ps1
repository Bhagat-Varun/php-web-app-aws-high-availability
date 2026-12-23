<#
.SYNOPSIS
  Verifies the Phase 2 data/security stack deployed by infra/phase2-data-iam.yaml.
.PARAMETER StackName
  CloudFormation stack name (default: php-student-app-phase2)
.PARAMETER Region
  AWS region (default: ap-south-1)
#>
param(
    [string]$StackName = 'php-student-app-phase2',
    [string]$Region = 'ap-south-1'
)

$ErrorActionPreference = 'Stop'
$failures = @()

function Assert([bool]$Condition, [string]$Message) {
    if ($Condition) { Write-Host "[PASS] $Message" -ForegroundColor Green }
    else { Write-Host "[FAIL] $Message" -ForegroundColor Red; $script:failures += $Message }
}

# IAM APIs return policy documents as JSON-encoded strings
function ParsePolicy([object]$Value) {
    if ($Value -is [string]) { return ($Value | ConvertFrom-Json) }
    return $Value
}

$outputsRaw = aws cloudformation describe-stacks --stack-name $StackName --region $Region --query 'Stacks[0].Outputs' --output json
if ($LASTEXITCODE -ne 0) { throw "Stack '$StackName' not found in $Region" }
$outputs = @{}
foreach ($o in ($outputsRaw | ConvertFrom-Json)) { $outputs[$o.OutputKey] = $o.OutputValue }

$dbId = $outputs['DBInstanceId']
$bucket = $outputs['BucketName']
$prefix = $outputs['ParameterPrefix']

$db = aws rds describe-db-instances --db-instance-identifier $dbId --region $Region --query 'DBInstances[0]' --output json | ConvertFrom-Json
Assert ($db.Engine -eq 'mysql') 'RDS engine is MySQL'
Assert ($db.EngineVersion -like '8.0*') 'RDS engine version is MySQL 8.0'
Assert ($db.MultiAZ -eq $true) 'RDS Multi-AZ enabled'
Assert ($db.PubliclyAccessible -eq $false) 'RDS is NOT publicly accessible'
Assert ($db.StorageEncrypted -eq $true) 'RDS storage encrypted'
Assert ($db.DBSubnetGroup.DBSubnetGroupName -eq 'php-app-db-subnets') 'RDS uses php-app-db-subnets'
Assert ($db.VpcSecurityGroups.Count -eq 1) 'RDS has exactly one VPC security group'

$subnetGroup = aws rds describe-db-subnet-groups --db-subnet-group-name php-app-db-subnets --region $Region --query 'DBSubnetGroups[0]' --output json | ConvertFrom-Json
Assert ($subnetGroup.Subnets.Count -eq 2) 'DB subnet group has 2 subnets'
Assert ((($subnetGroup.Subnets | ForEach-Object { $_.SubnetAvailabilityZone.Name } | Select-Object -Unique)).Count -eq 2) 'DB subnet group spans 2 AZs'

$pba = aws s3api get-public-access-block --bucket $bucket --region $Region --query 'PublicAccessBlockConfiguration' --output json | ConvertFrom-Json
Assert ($pba.BlockPublicAcls -and $pba.BlockPublicPolicy -and $pba.IgnorePublicAcls -and $pba.RestrictPublicBuckets) 'S3 blocks all public access'
$enc = aws s3api get-bucket-encryption --bucket $bucket --region $Region --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text
Assert ($enc -eq 'AES256') 'S3 uses SSE-S3 (AES256) encryption'
$policy = aws s3api get-bucket-policy --bucket $bucket --region $Region --query 'Policy' --output text | ConvertFrom-Json
Assert ([bool]($policy.Statement | Where-Object { $_.Sid -eq 'DenyInsecureTransport' })) 'S3 denies insecure (HTTP) transport'

$role = aws iam get-role --role-name php-app-ec2-role --query 'Role' --output json | ConvertFrom-Json
$trust = ParsePolicy $role.AssumeRolePolicyDocument
Assert ($trust.Statement[0].Principal.Service -eq 'ec2.amazonaws.com') 'IAM role trusts EC2 service'
$inline = ParsePolicy (aws iam get-role-policy --role-name php-app-ec2-role --policy-name php-app-least-privilege --query 'PolicyDocument' --output json | ConvertFrom-Json)
$sids = $inline.Statement | Select-Object -ExpandProperty Sid
Assert ($sids -contains 'ReadAppConfig' -and $sids -contains 'StudentImagesObjectAccess' -and $sids -contains 'ReadAppBundle' -and $sids -contains 'DecryptDbPassword') 'Inline policy includes SSM, KMS and scoped S3 access'
$imgRes = ($inline.Statement | Where-Object { $_.Sid -eq 'StudentImagesObjectAccess' }).Resource
Assert ($imgRes -like "arn:aws:s3:::$bucket/uploads/*") 'S3 permissions are scoped to uploads/* in the app bucket only'
$profile = aws iam get-instance-profile --instance-profile-name php-app-instance-profile --query 'InstanceProfile' --output json | ConvertFrom-Json
Assert ($profile.Roles[0].RoleName -eq 'php-app-ec2-role') 'Instance profile contains php-app-ec2-role'

$paramNames = @("$prefix/db/host", "$prefix/db/port", "$prefix/db/name", "$prefix/db/user", "$prefix/db/password", "$prefix/s3/bucket", "$prefix/app/admin-password")
foreach ($p in $paramNames) {
    $meta = aws ssm describe-parameters --parameter-filters "Key=Name,Values=$p,Option=Equals" --region $Region --query 'Parameters[0]' --output json | ConvertFrom-Json
    Assert ($null -ne $meta -and $meta.Name -eq $p) "SSM parameter exists: $p"
}
$secret = aws ssm get-parameter --name "$prefix/db/password" --with-decryption --region $Region --query 'Parameter' --output json | ConvertFrom-Json
Assert ($secret.Type -eq 'SecureString' -and $secret.Value.Length -ge 16) 'DB password is SecureString and decryptable by this caller'

Write-Host ''
if ($failures.Count -eq 0) { Write-Host 'ALL PHASE 2 CHECKS PASSED' -ForegroundColor Cyan; exit 0 }
else { Write-Host "$($failures.Count) CHECK(S) FAILED" -ForegroundColor Red; exit 1 }
