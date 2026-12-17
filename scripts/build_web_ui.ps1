# Build the PAIOS Local AI Flutter Web UI into assets/web_ui
$ErrorActionPreference = "Stop"

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
Push-Location $RepoRoot

try {
    $FlutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($FlutterCmd) {
        $FlutterBin = $FlutterCmd.Source
    } elseif (Test-Path "C:\Programs\Android\flutter\bin\flutter.bat") {
        $FlutterBin = "C:\Programs\Android\flutter\bin\flutter.bat"
    } else {
        throw "Flutter executable not found on PATH or at C:\Programs\Android\flutter\bin\flutter.bat"
    }

    $OutputDir = "assets/web_ui"
    Write-Host "Using Flutter: $FlutterBin" -ForegroundColor Cyan
    Write-Host "Building PAIOS Web UI -> $OutputDir ..." -ForegroundColor Cyan

    & $FlutterBin build web -t lib/main_web.dart --release --base-href / --no-web-resources-cdn -o $OutputDir
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build web failed with exit code $LASTEXITCODE"
    }

    # Prune debug symbols, unused skwasm/wimp/webparagraph runtimes, and duplicated app assets
    $FullOutputPath = Join-Path $RepoRoot $OutputDir
    if (Test-Path $FullOutputPath) {
        Get-ChildItem -Path $FullOutputPath -Recurse -Filter "*.symbols" | Remove-Item -Force -ErrorAction SilentlyContinue
        Get-ChildItem -Path (Join-Path $FullOutputPath "canvaskit") -Filter "skwasm*" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        Get-ChildItem -Path (Join-Path $FullOutputPath "canvaskit") -Filter "wimp*" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        foreach ($rel in @("canvaskit\webparagraph", "assets\assets\web_ui", "assets\assets\docs", "assets\assets\images", "assets\assets\prompts", "assets\assets\data", "assets\assets\additional_resources.json", "assets\NOTICES", "assets\pubspec.yaml", "assets\CHANGELOG.md", "assets\packages\fluttertoast")) {
            $target = Join-Path $FullOutputPath $rel
            if (Test-Path $target) { Remove-Item -Recurse -Force $target }
        }
        $Files = Get-ChildItem -Path $FullOutputPath -Recurse -File
        $TotalBytes = ($Files | Measure-Object -Property Length -Sum).Sum
        if (-not $TotalBytes) { $TotalBytes = 0 }
        $TotalMB = [math]::Round($TotalBytes / 1MB, 2)
        $TotalKB = [math]::Round($TotalBytes / 1KB, 1)
        Write-Host ""
        Write-Host "Build complete!" -ForegroundColor Green
        Write-Host "  Output: $FullOutputPath"
        Write-Host "  Files:  $($Files.Count)"
        Write-Host "  Size:   $TotalMB MB ($TotalKB KB)"
    } else {
        Write-Warning "Build succeeded, but output directory was not found at $FullOutputPath"
    }
} finally {
    Pop-Location
}
