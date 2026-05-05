# LocalSend Windows Packaging Script
# Copies all necessary files to a release folder

$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildDir = "$projectRoot\build\windows\x64\runner\Release"
$releaseDir = "$projectRoot\release\windows"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  LocalSend Windows Packaging" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# Check if build exists
if (-not (Test-Path "$buildDir\localsend.exe")) {
    Write-Host "[ERROR] Build not found at: $buildDir\localsend.exe" -ForegroundColor Red
    Write-Host "Please run 'flutter build windows --release' first" -ForegroundColor Yellow
    exit 1
}

Write-Host "[OK] Found build at: $buildDir" -ForegroundColor Green
Write-Host ""

# Create release directory
if (Test-Path $releaseDir) {
    Remove-Item -Recurse -Force $releaseDir
}
New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null
Write-Host "[OK] Created release directory: $releaseDir" -ForegroundColor Green

# Copy executable
Copy-Item "$buildDir\localsend.exe" -Destination "$releaseDir\"
Write-Host "[OK] Copied localsend.exe" -ForegroundColor Green

# Copy all DLLs and other files from build directory
$buildFiles = Get-ChildItem -Path $buildDir -File
foreach ($file in $buildFiles) {
    if ($file.Name -ne "localsend.exe") {
        Copy-Item $file.FullName -Destination "$releaseDir\"
        Write-Host "[OK] Copied $($file.Name)" -ForegroundColor Green
    }
}

# Copy data directory if exists
$dataDir = "$buildDir\data"
if (Test-Path $dataDir) {
    Copy-Item -Recurse $dataDir -Destination "$releaseDir\"
    Write-Host "[OK] Copied data directory" -ForegroundColor Green
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Packaging Complete!" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Release files are in: $releaseDir" -ForegroundColor Cyan
Write-Host ""
Write-Host "You can zip this folder and distribute it!" -ForegroundColor Yellow
Write-Host ""
