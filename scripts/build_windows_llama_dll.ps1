# scripts/build_windows_llama_dll.ps1
# Incremental local Windows x64 builder for windows/paios_llama.dll (AVX2 + Vulkan + libmtmd).
# Keeps build intermediates outside the repo in C:\Users\Puzzak\.cache\paios-native\
param(
    [switch]$Clean,
    [switch]$NoVulkan,
    [string]$CacheRoot = "C:\Users\Puzzak\.cache\paios-native",
    [string]$LlamaCommit = "fd27b2034905f8dadd8bd6d2cc44595f4929d391"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$env:PATH = "C:\Program Files\Git\cmd;" + $env:PATH

# Locate CMake (prefer PATH, fallback to Visual Studio bundled CMake)
$cmakeExe = (Get-Command cmake -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1)
if (-not $cmakeExe) {
    $vsWhere = "C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vsWhere) {
        $vsPath = & $vsWhere -latest -property installationPath 2>$null
        if ($vsPath) {
            $candidate = Join-Path $vsPath "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
            if (Test-Path $candidate) { $cmakeExe = $candidate }
        }
    }
}
if (-not $cmakeExe) {
    throw "Could not find cmake.exe in PATH or Visual Studio installation."
}

# Locate Vulkan SDK
$sdkRoot = $env:VULKAN_SDK
if ([string]::IsNullOrWhiteSpace($sdkRoot) -or -not (Test-Path "$sdkRoot\Bin\glslc.exe")) {
    if (Test-Path "C:\VulkanSDK\Bin\glslc.exe") {
        $sdkRoot = "C:\VulkanSDK"
    } else {
        $latestSdk = Get-ChildItem "C:\VulkanSDK" -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            Where-Object { Test-Path (Join-Path $_.FullName "Bin\glslc.exe") } |
            Select-Object -First 1
        if ($latestSdk) { $sdkRoot = $latestSdk.FullName }
    }
}

$vulkanFlag = "OFF"
if (-not $NoVulkan -and $sdkRoot -and (Test-Path "$sdkRoot\Include\vulkan\vulkan.h") -and (Test-Path "$sdkRoot\Bin\glslc.exe")) {
    $env:VULKAN_SDK = $sdkRoot
    $env:PATH = "$sdkRoot\Bin;" + $env:PATH
    $vulkanFlag = "ON"
}

$llamaDir = Join-Path $CacheRoot "llama.cpp"
$wrapperDir = Join-Path $CacheRoot "wrapper_win"
$buildDir = Join-Path $CacheRoot "out_win_x64"

New-Item -ItemType Directory -Force -Path $CacheRoot, $wrapperDir | Out-Null

# Ensure llama.cpp is checked out at the pinned commit
if (-not (Test-Path (Join-Path $llamaDir ".git"))) {
    Write-Host "==> Cloning llama.cpp ($LlamaCommit) into $llamaDir..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $llamaDir | Out-Null
    git -C $llamaDir init | Out-Null
    git -C $llamaDir remote add origin https://github.com/ggml-org/llama.cpp.git
}
$currentHead = (git -C $llamaDir rev-parse HEAD 2>$null)
if ($currentHead -ne $LlamaCommit) {
    Write-Host "==> Fetching pinned llama.cpp commit $LlamaCommit..." -ForegroundColor Cyan
    git -C $llamaDir fetch --depth 1 origin $LlamaCommit
    git -C $llamaDir checkout -f FETCH_HEAD
}

if ($Clean -and (Test-Path $buildDir)) {
    Write-Host "==> Cleaning $buildDir..." -ForegroundColor Yellow
    Remove-Item -Recurse -Force $buildDir
}

# Generate wrapper CMakeLists.txt pointing directly at repo's native/paios_llama_core.cpp
$nativeDirCmake = (Join-Path $ProjectRoot "native").Replace('\', '/')
$llamaDirCmake = $llamaDir.Replace('\', '/')
$cmakeListsPath = Join-Path $wrapperDir "CMakeLists.txt"
$cmakeContent = @"
cmake_minimum_required(VERSION 3.22)
project(paios_llama C CXX)
set(CMAKE_CXX_STANDARD 17)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_MTMD ON CACHE BOOL "" FORCE)
set(MTMD_VIDEO OFF CACHE BOOL "" FORCE)
set(LLAMA_CURL OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_G6NPU OFF CACHE BOOL "" FORCE)
add_subdirectory("$llamaDirCmake" llama_cpp_build)
add_library(paios_llama SHARED
  "$nativeDirCmake/paios_llama_core.cpp"
)
target_include_directories(paios_llama PRIVATE
  "$nativeDirCmake"
)
target_compile_definitions(paios_llama PRIVATE PAIOS_LLAMA_EXPORTS)
target_link_libraries(paios_llama PRIVATE llama ggml mtmd)
"@
[System.IO.File]::WriteAllText($cmakeListsPath, $cmakeContent, (New-Object System.Text.UTF8Encoding($false)))

if (-not (Test-Path (Join-Path $buildDir "CMakeCache.txt"))) {
    Write-Host "==> Configuring Windows x64 CMake (GGML_VULKAN=$vulkanFlag, GGML_AVX2=ON)..." -ForegroundColor Cyan
    & $cmakeExe -S $wrapperDir -B $buildDir -A x64 `
        -DGGML_G6NPU=OFF `
        -DGGML_NATIVE=OFF `
        -DGGML_AVX2=ON `
        -DGGML_VULKAN=$vulkanFlag
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Write-Host "==> Building paios_llama.dll (Release, parallel)..." -ForegroundColor Cyan
$sw = [System.Diagnostics.Stopwatch]::StartNew()
& $cmakeExe --build $buildDir --config Release --parallel --target paios_llama
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$sw.Stop()

$builtDll = Join-Path $buildDir "Release\paios_llama.dll"
if (-not (Test-Path $builtDll)) {
    throw "Build succeeded but DLL not found at $builtDll"
}

$repoDll = Join-Path $ProjectRoot "windows\paios_llama.dll"
Copy-Item $builtDll $repoDll -Force

$runnerReleaseDir = Join-Path $ProjectRoot "build\windows\x64\runner\Release"
if (Test-Path $runnerReleaseDir) {
    try {
        Copy-Item $builtDll (Join-Path $runnerReleaseDir "paios_llama.dll") -Force
    } catch {
        Write-Warning "Could not copy into Release runner dir (geminilocal.exe may be running): $_"
    }
}

$info = Get-Item $repoDll
Write-Host ("==> Built windows\paios_llama.dll ({0:N2} MB) in {1:N1}s!" -f ($info.Length / 1MB), $sw.Elapsed.TotalSeconds) -ForegroundColor Green
