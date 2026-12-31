# Builds medXfer's signed Android packages (#462, WP-8.3/WP-8.8): a universal APK (arm64 + 32-bit
# for WhatsApp / Web Share self-sharing), per-ABI split APKs with Play-compatible versionCode
# (-Pforce-version-code-ignoring-abi=true), and optionally the Play Store .aab (-Bundle).
# Refuses any APK signed with the Android debug key or whose versionCode differs from pubspec.yaml.
# Usage (PowerShell, from the repository root):
#   scripts\package-android.ps1 [-OutDir dir] [-Bundle]
param(
    [string]$OutDir = "",
    [switch]$Bundle
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $OutDir) { $OutDir = Join-Path $root "dist" }
$verMatch = (Select-String -Path (Join-Path $root "app\pubspec.yaml") -Pattern '^version:\s*([^+\s]+)\+(\d+)').Matches[0]
$version = $verMatch.Groups[1].Value
$buildNumber = $verMatch.Groups[2].Value

if (-not (Test-Path (Join-Path $root "app\android\key.properties"))) {
    throw "no app\android\key.properties: configure the release keystore first (docs\publication-android.md)"
}

& (Join-Path $root "scripts\build-lib.ps1") -Targets android-arm64
& (Join-Path $root "scripts\build-lib.ps1") -Targets android-arm
& (Join-Path $root "scripts\stage-app-native.ps1")

function Stop-Gradle {
    Push-Location (Join-Path $root "app\android")
    try { & .\gradlew.bat --stop | Out-Null } finally { Pop-Location }
}

Push-Location (Join-Path $root "app")
try {
    # The Dart packages of pubspec.lock, and no other version (lot C of the audit, H-21).
    flutter pub get --enforce-lockfile
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get --enforce-lockfile failed: pubspec.lock does not match" }
    # Universal APK (arm64-v8a + armeabi-v7a): installs on both 64-bit and 32-bit phones (#462).
    flutter build apk --release --target-platform android-arm64,android-arm
    if ($LASTEXITCODE -ne 0) { throw "flutter build universal apk failed" }
    Stop-Gradle
    # Split APKs with the exact pubspec versionCode (no +1000/+2000 ABI offset, #462) so a later
    # Google Play .aab update installs cleanly over GitHub/WhatsApp APKs.
    flutter build apk --release --split-per-abi --target-platform android-arm64,android-arm "-Pforce-version-code-ignoring-abi=true"
    if ($LASTEXITCODE -ne 0) { throw "flutter build split apks failed" }
    Stop-Gradle
    if ($Bundle) {
        flutter build appbundle --release --target-platform android-arm64,android-arm
        if ($LASTEXITCODE -ne 0) { throw "flutter build appbundle failed" }
        Stop-Gradle
    }
} finally { Pop-Location }

$sdk = Join-Path $env:LOCALAPPDATA "Android\Sdk"
$tools = Get-ChildItem (Join-Path $sdk "build-tools") -Directory | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
$apksigner = Join-Path $tools.FullName "apksigner.bat"
$aapt2 = Join-Path $tools.FullName "aapt2.exe"
New-Item -ItemType Directory -Force $OutDir | Out-Null

$artifacts = @(
    @{ Src = "app-release.apk"; Out = "medxfer-$version-android-universal.apk" },
    @{ Src = "app-arm64-v8a-release.apk"; Out = "medxfer-$version-android-arm64.apk" },
    @{ Src = "app-armeabi-v7a-release.apk"; Out = "medxfer-$version-android-arm.apk" }
)
foreach ($a in $artifacts) {
    $apk = Join-Path $root "app\build\app\outputs\flutter-apk\$($a.Src)"
    $certs = & $apksigner verify --print-certs $apk
    if ($LASTEXITCODE -ne 0) { throw "$($a.Src) signature does not verify" }
    if ($certs -match "CN=Android Debug") { throw "$($a.Src) is signed with the debug key" }
    if (Test-Path $aapt2) {
        $badge = (& $aapt2 dump badging $apk | Select-String "^package:") -join ""
        if ($badge -notmatch "name='com\.exansial\.medxfer'") { throw "$($a.Src) unexpected package: $badge" }
        if ($badge -notmatch "versionCode='$buildNumber'") { throw "$($a.Src) versionCode mismatch (want $buildNumber): $badge" }
    }
    $out = Join-Path $OutDir $a.Out
    Copy-Item -Force $apk $out
    $hash = (Get-FileHash -Algorithm SHA256 $out).Hash.ToLower()
    "{0}  {1:N1} Mo" -f $out, ((Get-Item $out).Length / 1MB)
    "SHA-256 $hash"
}
if ($Bundle) {
    $aab = Join-Path $root "app\build\app\outputs\bundle\release\app-release.aab"
    $outAab = Join-Path $OutDir "medxfer-$version-android.aab"
    Copy-Item -Force $aab $outAab
    $hash = (Get-FileHash -Algorithm SHA256 $outAab).Hash.ToLower()
    "{0}  {1:N1} Mo" -f $outAab, ((Get-Item $outAab).Length / 1MB)
    "SHA-256 $hash"
}
$certs | Select-String "Signer #1 certificate (DN|SHA-256)"
