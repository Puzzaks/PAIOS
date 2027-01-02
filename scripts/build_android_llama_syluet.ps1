# scripts/build_android_llama_syluet.ps1
# Offloads Android arm64-v8a (+ libg4_helper.so) and x86_64 libpaios_llama.so builds
# to Puzzak's local Ubuntu companion server `syluet` (192.168.88.7) over Gigabit LAN.
param(
    [ValidateSet("all", "arm64", "x86_64")]
    [string]$Abi = "all",
    [switch]$Clean
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$sw = [System.Diagnostics.Stopwatch]::StartNew()

Write-Host "==> Syncing native C/C++ sources to syluet:~/paios-native/src/..." -ForegroundColor Cyan
ssh syluet "mkdir -p ~/paios-native/src"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

scp `
    (Join-Path $ProjectRoot "native\paios_llama_core.cpp") `
    (Join-Path $ProjectRoot "native\paios_llama_c_api.h") `
    (Join-Path $ProjectRoot "android\app\src\main\cpp\paios_llama_jni.cpp") `
    "syluet:~/paios-native/src/"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$cleanFlag = if ($Clean) { "--clean" } else { "" }
Write-Host "==> Running incremental Android NDK build on syluet (abi=$Abi)..." -ForegroundColor Cyan
ssh syluet "bash ~/bin/build-paios-android.sh --abi $Abi $cleanFlag"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if ($Abi -eq "all" -or $Abi -eq "arm64") {
    $armDir = Join-Path $ProjectRoot "android\app\src\main\jniLibs\arm64-v8a"
    New-Item -ItemType Directory -Force -Path $armDir | Out-Null
    scp "syluet:~/paios-native/out_arm64/libpaios_llama.so" "syluet:~/paios-native/out_arm64/libg4_helper.so" "$armDir\"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

if ($Abi -eq "all" -or $Abi -eq "x86_64") {
    $x64Dir = Join-Path $ProjectRoot "android\app\src\main\jniLibs\x86_64"
    New-Item -ItemType Directory -Force -Path $x64Dir | Out-Null
    scp "syluet:~/paios-native/out_x86_64/libpaios_llama.so" "$x64Dir\"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$sw.Stop()
Write-Host ("==> Synced Android native libraries from syluet in {0:N1}s!" -f $sw.Elapsed.TotalSeconds) -ForegroundColor Green
Get-ChildItem (Join-Path $ProjectRoot "android\app\src\main\jniLibs") -Recurse -File |
    Select-Object FullName, @{N='MB';E={[math]::Round($_.Length/1MB,2)}}, LastWriteTime |
    Format-Table -AutoSize
