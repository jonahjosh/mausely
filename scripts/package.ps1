# Builds (optionally) and packs a portable zip:
#   dist\Mausely-<version>-win64.zip
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File scripts\package.ps1 [-BuildDir build] [-Version 0.2.0] [-SkipBuild]

[CmdletBinding()]
param(
    [string]$BuildDir = "build",
    [switch]$SkipBuild,
    [string]$Version = ""
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path -LiteralPath $root -PathType Container)) {
    throw "Could not determine the repository root from '$PSScriptRoot'."
}

$cmakeListsPath = Join-Path $root "CMakeLists.txt"
if (-not (Test-Path -LiteralPath $cmakeListsPath -PathType Leaf)) {
    throw "Missing $cmakeListsPath."
}

$projectVersionMatch = [regex]::Match(
    (Get-Content -LiteralPath $cmakeListsPath -Raw -Encoding utf8),
    'project\s*\(\s*mausely\s+VERSION\s+(?<version>[0-9]+\.[0-9]+\.[0-9]+)(?=\s|\))',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
if (-not $projectVersionMatch.Success) {
    throw "Could not find 'project(mausely VERSION x.y.z)' in $cmakeListsPath."
}
$projectVersion = $projectVersionMatch.Groups["version"].Value

$packageVersion = if ([string]::IsNullOrWhiteSpace($Version)) {
    $projectVersion
} else {
    $Version.Trim() -replace '^[vV]', ''
}
if ($packageVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
    throw "Version '$Version' must look like x.y.z (for example 0.2.0)."
}

$buildDirPath = if ([System.IO.Path]::IsPathRooted($BuildDir)) {
    [System.IO.Path]::GetFullPath($BuildDir)
} else {
    [System.IO.Path]::GetFullPath((Join-Path $root $BuildDir))
}
$binDir = Join-Path $buildDirPath "bin"

if ($SkipBuild) {
    Write-Host "Skipping build; verifying existing outputs in $binDir"
    foreach ($requiredName in @("mausely.exe", "onnxruntime.dll")) {
        $requiredPath = Join-Path $binDir $requiredName
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw "Expected build output is missing: $requiredPath. Build first or pass the correct -BuildDir."
        }
    }
    $builtModels = @(Get-ChildItem -LiteralPath (Join-Path $binDir "models") -Filter "*.onnx" -File -ErrorAction SilentlyContinue)
    if ($builtModels.Count -eq 0) {
        throw "Expected ONNX models in $(Join-Path $binDir 'models'). Build first or pass the correct -BuildDir."
    }
} else {
    Write-Host "Configuring $buildDirPath"
    cmake -S $root -B $buildDirPath -G Ninja -DCMAKE_BUILD_TYPE=Release
    if ($LASTEXITCODE -ne 0) {
        throw "CMake configure failed with exit code $LASTEXITCODE."
    }

    Write-Host "Building $buildDirPath"
    cmake --build $buildDirPath
    if ($LASTEXITCODE -ne 0) {
        throw "CMake build failed with exit code $LASTEXITCODE."
    }

    Write-Host "Running tests"
    ctest --test-dir $buildDirPath --output-on-failure
    if ($LASTEXITCODE -ne 0) {
        throw "Tests failed with exit code $LASTEXITCODE."
    }
}

$distDir = Join-Path $root "dist"
$stage = Join-Path $distDir "Mausely-$packageVersion"
$zipName = "Mausely-$packageVersion-win64.zip"
$zipPath = Join-Path $distDir $zipName

New-Item -ItemType Directory -Force -Path $distDir | Out-Null
if (Test-Path -LiteralPath $stage) {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
if (Test-Path -LiteralPath $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}

$stageModels = Join-Path $stage "models"
New-Item -ItemType Directory -Force -Path $stageModels | Out-Null

foreach ($binaryName in @("mausely.exe", "onnxruntime.dll")) {
    $source = Join-Path $binDir $binaryName
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "Expected build output is missing: $source."
    }
    Copy-Item -LiteralPath $source -Destination $stage -ErrorAction Stop
}

$builtModelDir = Join-Path $binDir "models"
$builtModels = @(Get-ChildItem -LiteralPath $builtModelDir -Filter "*.onnx" -File -ErrorAction SilentlyContinue)
if ($builtModels.Count -eq 0) {
    throw "Expected ONNX models in $builtModelDir. Build first or pass the correct -BuildDir."
}
foreach ($model in $builtModels) {
    Copy-Item -LiteralPath $model.FullName -Destination $stageModels -ErrorAction Stop
}

# Training reports are tiny metadata files; include them when present.
$reportDir = Join-Path $root "models"
if (Test-Path -LiteralPath $reportDir -PathType Container) {
    $reports = @(Get-ChildItem -LiteralPath $reportDir -Filter "*.json" -File -ErrorAction SilentlyContinue)
    foreach ($report in $reports) {
        Copy-Item -LiteralPath $report.FullName -Destination $stageModels -ErrorAction Stop
    }
}

foreach ($documentName in @("README.md", "LICENSE", "THIRD_PARTY_NOTICES.md", "CHANGELOG.md")) {
    $source = Join-Path $root $documentName
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "Required file is missing: $source."
    }
    Copy-Item -LiteralPath $source -Destination $stage -ErrorAction Stop
}

Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zipPath -CompressionLevel Optimal -Force
if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf)) {
    throw "Failed to create $zipPath."
}

$hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host ""
Write-Host "Created: $zipPath"
Write-Host "SHA-256: $hash"
