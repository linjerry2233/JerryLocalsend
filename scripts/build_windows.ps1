# LocalSend Windows 打包脚本
# 用于构建 Windows 桌面端应用

$ErrorActionPreference = "Stop"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  LocalSend Windows 构建脚本" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# 检查 Flutter 是否安装
Write-Host "[1/6] 检查 Flutter 环境..." -ForegroundColor Yellow
try {
    $flutterVersion = flutter --version 2>&1
    Write-Host "✓ Flutter 已安装" -ForegroundColor Green
    Write-Host $flutterVersion[0] -ForegroundColor Gray
} catch {
    Write-Host "✗ Flutter 未找到，请先安装 Flutter SDK" -ForegroundColor Red
    Write-Host "下载地址: https://flutter.dev/docs/get-started/install" -ForegroundColor Yellow
    exit 1
}

# 检查是否在项目根目录
Write-Host ""
Write-Host "[2/6] 检查项目目录..." -ForegroundColor Yellow
if (-not (Test-Path "pubspec.yaml")) {
    Write-Host "✗ 请在项目根目录运行此脚本" -ForegroundColor Red
    exit 1
}
Write-Host "✓ 项目目录正确" -ForegroundColor Green

# 安装依赖
Write-Host ""
Write-Host "[3/6] 安装依赖..." -ForegroundColor Yellow
try {
    flutter pub get
    Write-Host "✓ 依赖安装完成" -ForegroundColor Green
} catch {
    Write-Host "✗ 依赖安装失败" -ForegroundColor Red
    exit 1
}

# 启用 Windows 桌面支持
Write-Host ""
Write-Host "[4/6] 启用 Windows 桌面支持..." -ForegroundColor Yellow
flutter config --enable-windows-desktop
Write-Host "✓ Windows 桌面支持已启用" -ForegroundColor Green

# 构建 Windows Release 版本
Write-Host ""
Write-Host "[5/6] 构建 Windows Release 版本..." -ForegroundColor Yellow
Write-Host "这可能需要几分钟时间..." -ForegroundColor Gray
try {
    flutter build windows --release
    Write-Host "✓ Windows 构建完成" -ForegroundColor Green
} catch {
    Write-Host "✗ Windows 构建失败" -ForegroundColor Red
    exit 1
}

# 创建输出目录
Write-Host ""
Write-Host "[6/6] 准备分发文件..." -ForegroundColor Yellow
$buildDir = "build\windows\x64\runner\Release"
$outputDir = "build_output\windows"

if (-not (Test-Path $buildDir)) {
    Write-Host "✗ 构建目录不存在: $buildDir" -ForegroundColor Red
    exit 1
}

if (-not (Test-Path $outputDir)) {
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
}

# 复制构建产物
Write-Host "复制文件到输出目录..." -ForegroundColor Gray
Copy-Item -Path "$buildDir\*" -Destination $outputDir -Recurse -Force

# 创建 ZIP 压缩包
$zipPath = "build_output\LocalSend_Windows.zip"
if (Test-Path $zipPath) {
    Remove-Item $zipPath -Force
}
Write-Host "创建压缩包..." -ForegroundColor Gray
Compress-Archive -Path "$outputDir\*" -DestinationPath $zipPath -Force

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  构建成功！" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "输出目录: $outputDir" -ForegroundColor White
Write-Host "压缩包: $zipPath" -ForegroundColor White
Write-Host ""
Write-Host "可执行文件: $outputDir\localsend.exe" -ForegroundColor Cyan
Write-Host ""
Write-Host "按任意键退出..."
$null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
