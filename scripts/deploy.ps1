param(
    [string]$Environment = "dev",   # dev | test | prod
    [string]$ProjectName = "twin"
)
$ErrorActionPreference = "Stop"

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
    throw @"
Terraform executable not found.

Install Terraform, add it to PATH, or set TERRAFORM_PATH to the full path of terraform.exe
(e.g. `$env:TERRAFORM_PATH = 'C:\terraform\terraform.exe'`).
"@
}

function Invoke-Terraform {
    param(
        [Parameter(Mandatory = $true, ValueFromRemainingArguments = $true)]
        [string[]] $TfArgs
    )
    & $script:TerraformExe @TfArgs
    if ($LASTEXITCODE -ne 0) {
        throw "terraform $($TfArgs -join ' ') failed (exit code $LASTEXITCODE)"
    }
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
    throw @"
AWS CLI (aws) not found.

Install https://aws.amazon.com/cli/ or add aws to PATH, or set AWS_CLI_PATH to aws.exe
(e.g. `$env:AWS_CLI_PATH = 'C:\Program Files\Amazon\AWSCLIV2\aws.exe'`).
"@
}

$TerraformExe = Get-TerraformExecutable
$AwsExe = Get-AwsCliExecutable
$ProjectRoot = Split-Path $PSScriptRoot -Parent

Write-Host "Using Terraform: $TerraformExe" -ForegroundColor DarkGray
Write-Host "Using AWS CLI:  $AwsExe" -ForegroundColor DarkGray
Write-Host "Deploying $ProjectName to $Environment ..." -ForegroundColor Green

# 1. Build Lambda package
Set-Location $ProjectRoot
Write-Host "Building Lambda package..." -ForegroundColor Yellow
Set-Location backend
uv run deploy.py
Set-Location $ProjectRoot

# 2. Terraform workspace & apply
Set-Location (Join-Path $ProjectRoot "terraform")
Invoke-Terraform init -input=false

# Select workspace if it exists; otherwise create it
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "SilentlyContinue"
& $TerraformExe workspace select $Environment 2>$null | Out-Null
$ErrorActionPreference = $prevEap
if ($LASTEXITCODE -ne 0) {
    Invoke-Terraform workspace new $Environment
}

if ($Environment -eq "prod") {
    Invoke-Terraform apply -var-file="prod.tfvars" "-var=project_name=$ProjectName" "-var=environment=$Environment" -auto-approve
} else {
    Invoke-Terraform apply "-var=project_name=$ProjectName" "-var=environment=$Environment" -auto-approve
}

$ApiUrl = & $TerraformExe output -raw api_gateway_url
if ($LASTEXITCODE -ne 0) { throw "terraform output api_gateway_url failed" }
$FrontendBucket = & $TerraformExe output -raw s3_frontend_bucket
if ($LASTEXITCODE -ne 0) { throw "terraform output s3_frontend_bucket failed" }
$CustomUrl = ""
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "SilentlyContinue"
$CustomUrl = & $TerraformExe output -raw custom_domain_url 2>$null
$ErrorActionPreference = $prevEap
if ($LASTEXITCODE -ne 0) { $CustomUrl = "" }

# 3. Build + deploy frontend
Set-Location (Join-Path $ProjectRoot "frontend")

Write-Host "Setting API URL for production..." -ForegroundColor Yellow
"NEXT_PUBLIC_API_URL=$ApiUrl" | Out-File .env.production -Encoding utf8

npm install
npm run build
& $AwsExe s3 sync ".\out" "s3://$FrontendBucket/" --delete
if ($LASTEXITCODE -ne 0) {
    throw "aws s3 sync failed (exit code $LASTEXITCODE)"
}
Set-Location $ProjectRoot

# 4. Final summary (from project root; use -chdir for terraform state)
$terraformDir = Join-Path $ProjectRoot "terraform"
$CfUrl = & $TerraformExe "-chdir=$terraformDir" output -raw cloudfront_url
if ($LASTEXITCODE -ne 0) { throw "terraform output cloudfront_url failed" }

Write-Host "Deployment complete!" -ForegroundColor Green
Write-Host "CloudFront URL : $CfUrl" -ForegroundColor Cyan
if ($CustomUrl) {
    Write-Host "Custom domain  : $CustomUrl" -ForegroundColor Cyan
}
Write-Host "API Gateway    : $ApiUrl" -ForegroundColor Cyan
