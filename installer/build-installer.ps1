# Builds the Windows release (flutter build windows --release) and wraps it
# into an MSI installer with the WiX Toolset.
#
# Usage (on Windows, with Flutter + Visual Studio C++ workload installed):
#   .\installer\build-installer.ps1
#
# Output:
#   releases\GarminTrainingTransfer-<version>.msi
#   releases\GarminTrainingTransfer-latest.msi
#
# The MSI uses the same UpgradeCode as the original WPF app (1.x), so it
# performs an in-place major upgrade of an existing installation, appears in
# Apps & features with the version from pubspec.yaml, and creates Start Menu
# and Desktop shortcuts. (Settings/secrets are not migrated from the WPF app:
# the Flutter app stores them under its own app-data folder, so credentials
# need to be entered once after upgrading.)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$pubspec = Join-Path $projectRoot 'pubspec.yaml'
$publishDir = Join-Path $projectRoot 'build\windows\x64\runner\Release'
$releaseDir = Join-Path $projectRoot 'releases'

$versionLine = (Get-Content $pubspec | Where-Object { $_ -match '^version:' } | Select-Object -First 1)
if (-not $versionLine) { throw "No version found in $pubspec" }
$version = ($versionLine -replace '^version:\s*', '').Split('+')[0].Trim()
if ([string]::IsNullOrWhiteSpace($version)) { throw "Empty version in $pubspec" }

New-Item -ItemType Directory -Force -Path $releaseDir | Out-Null

Write-Host "Building Garmin Training Transfer $version (flutter build windows --release)..."
Push-Location $projectRoot
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed with exit code $LASTEXITCODE" }
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
}
if (-not (Test-Path (Join-Path $publishDir 'GarminTransfer.exe'))) {
    throw "Expected exe not found in $publishDir"
}

# Make sure the WiX CLI is available (installs the .NET tool if needed).
if (-not (Get-Command wix -ErrorAction SilentlyContinue)) {
    Write-Host "WiX not found; installing wix 6.0.2 as a .NET global tool..."
    dotnet tool install --global wix --version 6.0.2
    if ($LASTEXITCODE -ne 0) { throw "dotnet tool install wix failed with exit code $LASTEXITCODE" }
    $env:PATH = "$env:USERPROFILE\.dotnet\tools;$env:PATH"
}
wix extension add --global WixToolset.UI.wixext/6.0.2

$msi = Join-Path $releaseDir "GarminTrainingTransfer-$version.msi"
$slash = { param($p) $p.Replace('\', '/') }

Write-Host "Building MSI..."
$wixArgs = @(
    'build',
    (Join-Path $PSScriptRoot 'Package.wxs'),
    '-arch', 'x64',
    '-ext', 'WixToolset.UI.wixext',
    '-d', "ProductVersion=$version",
    '-d', "PublishDir=$( & $slash $publishDir )",
    '-d', "ProjectRoot=$( & $slash $projectRoot )",
    '-pdbtype', 'none',
    '-out', $msi
)
& wix @wixArgs
if ($LASTEXITCODE -ne 0) { throw "wix build failed with exit code $LASTEXITCODE" }

Copy-Item $msi (Join-Path $releaseDir 'GarminTrainingTransfer-latest.msi') -Force

Write-Host ""
Write-Host "Installer ready:"
Write-Host "  $msi"
Write-Host "  $(Join-Path $releaseDir 'GarminTrainingTransfer-latest.msi')"
