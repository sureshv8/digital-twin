param(
    [Parameter(Mandatory = $true)]
    [string]$Environment,
    [string]$ProjectName = "twin"
)
$ErrorActionPreference = "Stop"

if ($Environment -notmatch '^(dev|test|prod)$') {
    Write-Host "Invalid environment '$Environment'. Use dev, test, or prod." -ForegroundColor Red
    exit 1
}

function Get-TerraformExecutable {
    if ($env:TERRAFORM_PATH -and (Test-Path -LiteralPath $env:TERRAFORM_PATH)) {
        return (Resolve-Path -LiteralPath $env:TERRAFORM_PATH).Path
    }
    foreach ($dir in @('C:\terraform', 'C:\terrform')) {
        $exe = Join-Path $dir 'terraform.exe'
        if (Test-Path -LiteralPath $exe) {
            return $exe
        }
    }
    $cmd = Get-Command terraform -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    throw "Terraform not found. Set TERRAFORM_PATH or install Terraform."
}

function Get-AwsCliExecutable {
    foreach ($key in @('AWS_CLI_PATH', 'AWS_PATH')) {
        $p = [Environment]::GetEnvironmentVariable($key, 'Process')
        if (-not $p) { $p = [Environment]::GetEnvironmentVariable($key, 'User') }
        if (-not $p) { $p = [Environment]::GetEnvironmentVariable($key, 'Machine') }
        if ($p -and (Test-Path -LiteralPath $p)) {
            return (Resolve-Path -LiteralPath $p).Path
        }
    }
    $msiAws = "${env:ProgramFiles}\Amazon\AWSCLIV2\aws.exe"
    if (Test-Path -LiteralPath $msiAws) {
        return $msiAws
    }
    $msiAwsX86 = "${env:ProgramFiles(x86)}\Amazon\AWSCLIV2\aws.exe"
    if (Test-Path -LiteralPath $msiAwsX86) {
        return $msiAwsX86
    }
    $cmd = Get-Command aws -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    throw "AWS CLI not found. Set AWS_CLI_PATH or install AWS CLI v2."
}

function Invoke-Terraform {
    param([Parameter(Mandatory = $true, ValueFromRemainingArguments = $true)][string[]]$TfArgs)
    & $script:TerraformExe @TfArgs
    if ($LASTEXITCODE -ne 0) {
        throw "terraform $($TfArgs -join ' ') failed (exit code $LASTEXITCODE)"
    }
}

$TerraformExe = Get-TerraformExecutable
$AwsExe = Get-AwsCliExecutable
$ProjectRoot = Split-Path $PSScriptRoot -Parent
$terraformDir = Join-Path $ProjectRoot "terraform"

Write-Host "Using Terraform: $TerraformExe" -ForegroundColor DarkGray
Write-Host "Using AWS CLI:  $AwsExe" -ForegroundColor DarkGray
Write-Host "Destroying $ProjectName ($Environment)..." -ForegroundColor Yellow

Set-Location $terraformDir
Invoke-Terraform init -input=false

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "SilentlyContinue"
& $TerraformExe workspace select $Environment 2>$null | Out-Null
$ErrorActionPreference = $prevEap
if ($LASTEXITCODE -ne 0) {
    Write-Host "Workspace '$Environment' does not exist or is not selectable." -ForegroundColor Red
    & $TerraformExe workspace list
    exit 1
}

$accountId = (& $AwsExe sts get-caller-identity --query Account --output text).Trim()
if (-not $accountId) {
    throw "Could not get AWS account ID (aws sts get-caller-identity)."
}

$FrontendBucket = "$ProjectName-$Environment-frontend-$accountId"
$MemoryBucket = "$ProjectName-$Environment-memory-$accountId"

Write-Host "Emptying S3 buckets (if present)..." -ForegroundColor Yellow
foreach ($bucket in @($FrontendBucket, $MemoryBucket)) {
    & $AwsExe s3 ls "s3://$bucket" 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  s3 rm --recursive s3://$bucket" -ForegroundColor Gray
        & $AwsExe s3 rm "s3://$bucket" --recursive
    }
}

Write-Host "Running terraform destroy..." -ForegroundColor Yellow
if ($Environment -eq "prod" -and (Test-Path "prod.tfvars")) {
    Invoke-Terraform destroy -var-file="prod.tfvars" "-var=project_name=$ProjectName" "-var=environment=$Environment" -auto-approve
} else {
    Invoke-Terraform destroy "-var=project_name=$ProjectName" "-var=environment=$Environment" -auto-approve
}

Write-Host "Destroy complete for workspace '$Environment'." -ForegroundColor Green
Write-Host "To delete the workspace: terraform workspace select default; terraform workspace delete $Environment" -ForegroundColor Cyan
