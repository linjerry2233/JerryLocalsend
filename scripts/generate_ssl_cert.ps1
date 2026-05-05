# Generate SSL certificate for LocalSend
# Requires OpenSSL to be installed

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectDir = Split-Path -Parent $scriptDir
$assetsDir = Join-Path $projectDir "assets"
$certDir = Join-Path $assetsDir "certs"
$opensslPath = "E:\Mysoftware\OpenSSL-Win64\bin\openssl.exe"

# Create cert directory if it doesn't exist
if (-not (Test-Path $certDir)) {
    New-Item -ItemType Directory -Path $certDir -Force | Out-Null
    Write-Host "Created certificate directory: $certDir"
}

$certPath = Join-Path $certDir "server.crt"
$keyPath = Join-Path $certDir "server.key"

Write-Host "Generating SSL certificate..."
Write-Host "Certificate: $certPath"
Write-Host "Private key: $keyPath"

# Generate private key
& $opensslPath genrsa -out $keyPath 2048
if ($LASTEXITCODE -ne 0) {
    Write-Host "Failed to generate private key" -ForegroundColor Red
    exit 1
}

# Generate certificate signing request
$csrPath = Join-Path $certDir "server.csr"
& $opensslPath req -new -key $keyPath -out $csrPath -subj "/CN=LocalSend/O=LocalSend/C=US"
if ($LASTEXITCODE -ne 0) {
    Write-Host "Failed to generate CSR" -ForegroundColor Red
    exit 1
}

# Generate self-signed certificate
& $opensslPath x509 -req -days 3650 -in $csrPath -signkey $keyPath -out $certPath
if ($LASTEXITCODE -ne 0) {
    Write-Host "Failed to generate certificate" -ForegroundColor Red
    exit 1
}

# Clean up CSR
Remove-Item $csrPath -Force

Write-Host ""
Write-Host "SSL certificate generated successfully!" -ForegroundColor Green
Write-Host "Certificate: $certPath"
Write-Host "Private key: $keyPath"
Write-Host ""
Write-Host "The certificate is valid for 10 years."
