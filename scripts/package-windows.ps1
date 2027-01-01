# Builds medXfer's Windows packages (WP-B.6, WP-8.8): a portable zip folder with the core
# (medxfer.dll) and Visual C++ runtime, and optionally an Inno Setup installer (-Installer)
# that configures and removes the Windows Defender Firewall rule for medxfer.exe.
# Usage (PowerShell, from the repository root):
#   scripts\package-windows.ps1 [-OutDir dir] [-Installer] [-LlvmMingw dir] [-Iscc path]
# Prerequisites: those of scripts\build-lib.ps1 (Go, llvm-mingw), Flutter, Visual Studio's C++
# tools, and Inno Setup 6 when -Installer is set.
param(
    [string]$OutDir = "",
    [switch]$Installer,
    [string]$LlvmMingw = "",
    [string]$Iscc = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $OutDir) { $OutDir = Join-Path $root "dist" }
$version = ((Select-String -Path (Join-Path $root "app\pubspec.yaml") -Pattern '^version:\s*([^+\s]+)').Matches[0].Groups[1].Value)

$buildLibArgs = @{ Targets = @("windows") }
if ($LlvmMingw) { $buildLibArgs.LlvmMingw = $LlvmMingw }
& (Join-Path $root "scripts\build-lib.ps1") @buildLibArgs
& (Join-Path $root "scripts\stage-app-native.ps1")

$release = Join-Path $root "app\build\windows\x64\runner\Release"
# The build adds to this folder, never empties it: a library of an earlier build stayed and was
# shipped (flutter_zxing.dll, removed in #229, still in the packages of 2 November). Built afresh.
Remove-Item -Recurse -Force $release -ErrorAction SilentlyContinue
Push-Location (Join-Path $root "app")
try {
    # The Dart packages of pubspec.lock, and no other version (lot C of the audit, H-21).
    flutter pub get --enforce-lockfile
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get --enforce-lockfile failed: pubspec.lock does not match" }
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed" }
} finally { Pop-Location }

# What a Windows without development tools lacks (G2A-08): the core and the C++ runtime.
foreach ($f in "medxfer.exe", "medxfer.dll", "flutter_windows.dll", "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll") {
    if (-not (Test-Path (Join-Path $release $f))) { throw "missing in the package: $f" }
}

$name = "medxfer-$version-windows-x64"
New-Item -ItemType Directory -Force $OutDir | Out-Null
$outAbs = (Resolve-Path $OutDir).Path
$stage = Join-Path $outAbs $name
$zip = "$stage.zip"
Remove-Item -Recurse -Force $stage, $zip -ErrorAction SilentlyContinue
Copy-Item -Recurse $release $stage
Compress-Archive -Path $stage -DestinationPath $zip
Remove-Item -Recurse -Force $stage

$hash = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower()
"{0}  {1:N1} Mo" -f $zip, ((Get-Item $zip).Length / 1MB)
"SHA-256 $hash"

if ($Installer) {
    $isccPath = $Iscc
    if (-not $isccPath) {
        $cmd = Get-Command iscc -ErrorAction SilentlyContinue
        if ($cmd) { $isccPath = $cmd.Source }
    }
    if (-not $isccPath) {
        foreach ($candidate in @(
            "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
            "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
            "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
        )) {
            if ($candidate -and (Test-Path $candidate)) { $isccPath = $candidate; break }
        }
    }
    if (-not $isccPath -or -not (Test-Path $isccPath)) {
        throw "Inno Setup compiler (ISCC.exe) not found (install Inno Setup 6 or pass -Iscc)"
    }
    $iss = Join-Path $root "packaging\windows\medxfer.iss"
    $setupBase = "$name-setup"
    $setup = Join-Path $outAbs "$setupBase.exe"
    Remove-Item -Force $setup -ErrorAction SilentlyContinue
    & $isccPath "/DMyAppVersion=$version" "/DMySourceDir=$release" "/DMyRepoRoot=$root" "/DMyOutputDir=$outAbs" "/DMyOutputBaseFilename=$setupBase" $iss
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed with exit code $LASTEXITCODE" }
    if (-not (Test-Path $setup)) { throw "missing installer output: $setup" }
    $setupHash = (Get-FileHash -Algorithm SHA256 $setup).Hash.ToLower()
    "{0}  {1:N1} Mo" -f $setup, ((Get-Item $setup).Length / 1MB)
    "SHA-256 $setupHash"
}
