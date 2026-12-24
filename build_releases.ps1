# build_releases.ps1
param(
    [switch]$ApkOnly,
    [switch]$AabOnly,
    [switch]$FDroidOnly,
    [switch]$TelegramOnly,
    [switch]$TelegramDebug,
    [switch]$SkipFDroid,
    [string]$OutputDir = "build"
)

$exclusiveCount = (@($ApkOnly, $AabOnly, $FDroidOnly, $TelegramOnly) | Where-Object { $_ }).Count
if ($exclusiveCount -gt 1) {
    Write-Error "Error: -ApkOnly, -AabOnly, -FDroidOnly, and -TelegramOnly are mutually exclusive."
    exit 1
}

$ProjectRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

Write-Host "--- Starting PAIOS Build Process ---"

$PubspecPath = Join-Path $ProjectRoot "pubspec.yaml"
if (-not (Test-Path $PubspecPath)) {
    Write-Error "Error: Could not find $PubspecPath."
    exit 1
}

# 1. Parse version from pubspec.yaml
$VersionName = ""
$VersionCode = ""

$Content = Get-Content $PubspecPath -Encoding UTF8
foreach ($Line in $Content) {
    if ($Line -match "version:\s*([0-9\.]+)\+([0-9]+)") {
        $VersionName = $Matches[1]
        $VersionCode = $Matches[2]
        break
    }
}

if ($VersionName -eq "" -or $VersionCode -eq "") {
    Write-Error "Error: Could not find 'version: X.Y.Z+BUILD' in $PubspecPath"
    exit 1
}

Write-Host "Version: $VersionName"
Write-Host "Build: $VersionCode"

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = "build"
}
if (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $ProjectRoot $OutputDir
}
if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

$BuildGitHub   = -not $AabOnly -and -not $FDroidOnly -and -not $TelegramOnly
$BuildFDroid   = (-not $ApkOnly -and -not $AabOnly -and -not $TelegramOnly -and -not $SkipFDroid) -or $FDroidOnly
$BuildTelegram = [bool]$TelegramOnly
$BuildAab      = -not $ApkOnly -and -not $FDroidOnly -and -not $TelegramOnly
$TotalSteps    = (@($BuildGitHub, $BuildFDroid, $BuildTelegram, $BuildAab) | Where-Object { $_ }).Count
$StepIndex   = 0

Push-Location $ProjectRoot
try {
    # 2. Build APK for GitHub
    if ($BuildGitHub) {
        $StepIndex++
        Write-Host "Step $StepIndex/$TotalSteps`: Building APK (GitHub)..."
        $ApkSuffix = "GitHub"
        $FullApkName = "PAIOS_v" + $VersionName + "_" + $ApkSuffix + ".apk"
        $BuildNameGit = $VersionName + "-" + $ApkSuffix

        # Using spaces instead of = to ensure Flutter CLI parses correctly
        flutter build apk --release --build-name $BuildNameGit --build-number $VersionCode
        if ($LASTEXITCODE -ne 0) {
            Write-Error "APK Build Failed (exit code $LASTEXITCODE)"
            exit 1
        }

        $SourceApk = Join-Path $ProjectRoot "build\app\outputs\flutter-apk\app-release.apk"
        if (-not (Test-Path $SourceApk)) {
            Write-Error "APK Build succeeded but output not found at $SourceApk"
            exit 1
        }
        $TargetApk = Join-Path $OutputDir $FullApkName
        Copy-Item $SourceApk $TargetApk -Force
        Write-Host "Saved APK to: $TargetApk"
    }

    # 3. Build APK for F-Droid (self-hosted repo flavor, Firebase Gradle plugins excluded)
    if ($BuildFDroid) {
        $StepIndex++
        Write-Host "Step $StepIndex/$TotalSteps`: Building APK (F-Droid, noFirebase=true)..."
        $FDroidSuffix = "FDroid"
        $FullFDroidName = "PAIOS_v" + $VersionName + "_" + $FDroidSuffix + ".apk"
        $BuildNameFDroid = $VersionName + "-" + $FDroidSuffix

        flutter build apk --release --build-name $BuildNameFDroid --build-number $VersionCode --dart-define=PAIOS_NO_FIREBASE=true --android-project-arg noFirebase=true
        if ($LASTEXITCODE -ne 0) {
            Write-Error "F-Droid APK Build Failed (exit code $LASTEXITCODE)"
            exit 1
        }

        $SourceApk = Join-Path $ProjectRoot "build\app\outputs\flutter-apk\app-release.apk"
        if (-not (Test-Path $SourceApk)) {
            Write-Error "F-Droid APK Build succeeded but output not found at $SourceApk"
            exit 1
        }
        $TargetFDroid = Join-Path $OutputDir $FullFDroidName
        Copy-Item $SourceApk $TargetFDroid -Force
        Write-Host "Saved F-Droid APK to: $TargetFDroid"
    }

    # 3b. Build APK for Telegram Testing (arm64-v8a so it fits under Telegram's 50 MB Bot API upload limit)
    if ($BuildTelegram) {
        $StepIndex++
        $ModeFlag = if ($TelegramDebug) { "--debug" } else { "--release" }
        $ApkOutName = if ($TelegramDebug) { "app-debug.apk" } else { "app-release.apk" }
        $TgSuffix = if ($TelegramDebug) { "Telegram-debug" } else { "Telegram" }
        Write-Host "Step $StepIndex/$TotalSteps`: Building APK ($TgSuffix, arm64-v8a, $ModeFlag)..."
        $FullTgName = "PAIOS_v" + $VersionName + "_" + $TgSuffix + ".apk"
        $BuildNameTg = $VersionName + "-" + $TgSuffix

        flutter build apk $ModeFlag --target-platform android-arm64 --build-name $BuildNameTg --build-number $VersionCode
        if ($LASTEXITCODE -ne 0) {
            Write-Error "Telegram APK Build Failed (exit code $LASTEXITCODE)"
            exit 1
        }

        $SourceApk = Join-Path $ProjectRoot "build\app\outputs\flutter-apk\$ApkOutName"
        if (-not (Test-Path $SourceApk)) {
            Write-Error "Telegram APK Build succeeded but output not found at $SourceApk"
            exit 1
        }
        $TargetTg = Join-Path $OutputDir $FullTgName
        Copy-Item $SourceApk $TargetTg -Force
        Write-Host "Saved Telegram APK to: $TargetTg"
    }

    # 4. Build AAB for Play Store
    if ($BuildAab) {
        $StepIndex++
        Write-Host "Step $StepIndex/$TotalSteps`: Building AAB (Play Store)..."
        $AabSuffix = "PlayStore"
        $FullAabName = "PAIOS_v" + $VersionName + "_" + $AabSuffix + ".aab"
        $BuildNamePlay = $VersionName + "-" + $AabSuffix

        flutter build appbundle --release --build-name $BuildNamePlay --build-number $VersionCode
        if ($LASTEXITCODE -ne 0) {
            Write-Error "AAB Build Failed (exit code $LASTEXITCODE)"
            exit 1
        }

        $SourceAab = Join-Path $ProjectRoot "build\app\outputs\bundle\release\app-release.aab"
        if (-not (Test-Path $SourceAab)) {
            Write-Error "AAB Build succeeded but output not found at $SourceAab"
            exit 1
        }
        $TargetAab = Join-Path $OutputDir $FullAabName
        Copy-Item $SourceAab $TargetAab -Force
        Write-Host "Saved AAB to: $TargetAab"
    }
} finally {
    Pop-Location
}

Write-Host "Done."
exit 0
