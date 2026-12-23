<#
.SYNOPSIS
  Verifies the Phase 1 VPC stack deployed by infra/phase1-vpc.yaml.
.DESCRIPTION
  Checks VPC, subnets, AZ spread, IGW, NAT gateways, route tables,
  S3 Gateway endpoint and the ALB -> EC2 -> RDS security group chain.
  Exits with code 1 if any assertion fails.
.PARAMETER StackName
  CloudFormation stack name (default: php-student-app-phase1)
.PARAMETER Region
  AWS region (default: ap-south-1)
#>
param(
    [string]$StackName = 'php-student-app-phase1',
    [string]$Region = 'ap-south-1'
)

$ErrorActionPreference = 'Stop'
$failures = @()

function Assert([bool]$Condition, [string]$Message) {
    if ($Condition) {
        Write-Host "[PASS] $Message" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] $Message" -ForegroundColor Red
        $script:failures += $Message
    }
}

$outputsRaw = aws cloudformation describe-stacks --stack-name $StackName --region $Region --query 'Stacks[0].Outputs' --output json
if ($LASTEXITCODE -ne 0) { throw "Stack '$StackName' not found in $Region" }
$outputs = @{}
foreach ($o in ($outputsRaw | ConvertFrom-Json)) {
    $outputs[$o.OutputKey] = $o.OutputValue
}

$vpcId = $outputs['VpcId']
$sgAlb = $outputs['SGALBId']
$sgApp = $outputs['SGAppId']
$sgRds = $outputs['SGRDSId']

$vpc = aws ec2 describe-vpcs --vpc-ids $vpcId --region $Region --query 'Vpcs[0]' --output json | ConvertFrom-Json
Assert ($vpc.CidrBlock -eq '10.0.0.0/16') 'VPC CIDR is 10.0.0.0/16'
$dnsHostnames = aws ec2 describe-vpc-attribute --vpc-id $vpcId --attribute enableDnsHostnames --region $Region --query 'EnableDnsHostnames.Value' --output text
$dnsSupport = aws ec2 describe-vpc-attribute --vpc-id $vpcId --attribute enableDnsSupport --region $Region --query 'EnableDnsSupport.Value' --output text
Assert ($dnsHostnames -eq 'True') 'DNS hostnames enabled'
Assert ($dnsSupport -eq 'True') 'DNS resolution enabled'

$subnets = aws ec2 describe-subnets --filters "Name=vpc-id,Values=$vpcId" --region $Region --query 'Subnets' --output json | ConvertFrom-Json
Assert ($subnets.Count -eq 4) 'Exactly 4 subnets created'
$nameOf = @{}
foreach ($s in $subnets) {
    $tag = $s.Tags | Where-Object { $_.Key -eq 'Name' } | Select-Object -First 1
    if ($tag) { $nameOf[$tag.Value] = $s }
}
Assert ($nameOf.ContainsKey('public-1a') -and $nameOf['public-1a'].MapPublicIpOnLaunch) 'public-1a auto-assigns public IP'
Assert ($nameOf.ContainsKey('public-1b') -and $nameOf['public-1b'].MapPublicIpOnLaunch) 'public-1b auto-assigns public IP'
Assert ($nameOf.ContainsKey('private-1a') -and -not $nameOf['private-1a'].MapPublicIpOnLaunch) 'private-1a has no public IP'
Assert ($nameOf.ContainsKey('private-1b') -and -not $nameOf['private-1b'].MapPublicIpOnLaunch) 'private-1b has no public IP'
Assert ($nameOf['public-1a'].AvailabilityZone -eq $nameOf['private-1a'].AvailabilityZone) 'AZ1 public/private subnets share an AZ'
Assert ($nameOf['public-1b'].AvailabilityZone -eq $nameOf['private-1b'].AvailabilityZone) 'AZ2 public/private subnets share an AZ'
Assert ($nameOf['public-1a'].AvailabilityZone -ne $nameOf['public-1b'].AvailabilityZone) 'Subnets span 2 distinct AZs'

$igw = aws ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$vpcId" --region $Region --query 'InternetGateways' --output json | ConvertFrom-Json
Assert ($igw.Count -eq 1) 'Exactly 1 Internet Gateway attached'

$nats = aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$vpcId" "Name=state,Values=available" --region $Region --query 'NatGateways' --output json | ConvertFrom-Json
Assert ($nats.Count -eq 2) 'Exactly 2 available NAT Gateways (one per AZ)'
Assert (($nats | Select-Object -ExpandProperty SubnetId -Unique).Count -eq 2) 'NAT Gateways are in 2 different public subnets'

$routes = aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$vpcId" --region $Region --query 'RouteTables' --output json | ConvertFrom-Json
$rtByName = @{}
foreach ($rt in $routes) {
    $tag = $rt.Tags | Where-Object { $_.Key -eq 'Name' } | Select-Object -First 1
    if ($tag) { $rtByName[$tag.Value] = $rt }
}
Assert ([bool]($rtByName['rt-public'].Routes | Where-Object { $_.DestinationCidrBlock -eq '0.0.0.0/0' -and $_.GatewayId -like 'igw-*' })) 'Public route table sends 0.0.0.0/0 to IGW'
Assert ([bool]($rtByName['rt-private-1a'].Routes | Where-Object { $_.DestinationCidrBlock -eq '0.0.0.0/0' -and $_.NatGatewayId -eq ($nats | Where-Object { $_.SubnetId -eq $nameOf['public-1a'].SubnetId }).NatGatewayId })) 'Private 1a routes to NAT in same AZ'
Assert ([bool]($rtByName['rt-private-1b'].Routes | Where-Object { $_.DestinationCidrBlock -eq '0.0.0.0/0' -and $_.NatGatewayId -eq ($nats | Where-Object { $_.SubnetId -eq $nameOf['public-1b'].SubnetId }).NatGatewayId })) 'Private 1b routes to NAT in same AZ'

$endpoints = aws ec2 describe-vpc-endpoints --filters "Name=vpc-id,Values=$vpcId" --region $Region --query 'VpcEndpoints' --output json | ConvertFrom-Json
Assert ($endpoints.Count -eq 1 -and $endpoints[0].VpcEndpointType -eq 'Gateway' -and $endpoints[0].State -eq 'available') 'S3 Gateway VPC Endpoint available'

$sgs = aws ec2 describe-security-groups --group-ids $sgAlb $sgApp $sgRds --region $Region --query 'SecurityGroups' --output json | ConvertFrom-Json
$sgMap = @{}
foreach ($g in $sgs) { $sgMap[$g.GroupId] = $g }
Assert ($null -ne $sgMap[$sgAlb] -and $sgMap[$sgAlb].IpPermissions.Count -eq 1 -and $sgMap[$sgAlb].IpPermissions[0].IpRanges[0].CidrIp -eq '0.0.0.0/0' -and $sgMap[$sgAlb].IpPermissions[0].FromPort -eq 80) 'sg-alb allows :80 from internet only'
Assert ($null -ne $sgMap[$sgApp] -and $sgMap[$sgApp].IpPermissions.Count -eq 1 -and $sgMap[$sgApp].IpPermissions[0].UserIdGroupPairs[0].GroupId -eq $sgAlb -and $sgMap[$sgApp].IpPermissions[0].FromPort -eq 80) 'sg-app allows :80 only from sg-alb'
Assert ($null -ne $sgMap[$sgRds] -and $sgMap[$sgRds].IpPermissions.Count -eq 1 -and $sgMap[$sgRds].IpPermissions[0].UserIdGroupPairs[0].GroupId -eq $sgApp -and $sgMap[$sgRds].IpPermissions[0].FromPort -eq 3306) 'sg-rds allows :3306 only from sg-app'

Write-Host ''
if ($failures.Count -eq 0) {
    Write-Host 'ALL PHASE 1 CHECKS PASSED' -ForegroundColor Cyan
    exit 0
} else {
    Write-Host "$($failures.Count) CHECK(S) FAILED" -ForegroundColor Red
    exit 1
}
