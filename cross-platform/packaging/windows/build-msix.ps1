<#
.SYNOPSIS
    Build and package ReelBrief as a Windows MSIX ready for Microsoft Partner Center.

.DESCRIPTION
    The package holds the tray app (reelbrief-desktop.exe with its Qt DLLs, from -DesktopStage) and the notes
    tool (reelbrief-cli.exe, built here) side by side: the app looks for reelbrief-cli.exe next to itself.
    Produce -DesktopStage with desktop\tools\stage-windows.ps1 after building the Qt app.

.EXAMPLE
    .\build-msix.ps1 -DesktopStage ..\desktop\stage -Version "0.1.0.0" -Publisher "CN=YOUR-PUBLISHER-ID"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$DesktopStage,
    [string]$Version = "0.1.0.0",
    [string]$Publisher = "",
    [string]$Arch = "x64",
    [string]$OutputDir = "dist"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path (Join-Path $DesktopStage "reelbrief-desktop.exe"))) {
    throw "-DesktopStage '$DesktopStage' has no reelbrief-desktop.exe; run desktop\tools\stage-windows.ps1 first"
}
$DesktopStage = (Resolve-Path $DesktopStage).Path

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$WorkspaceDir = Resolve-Path (Join-Path $ScriptDir "..\..")
$RepoRoot = Resolve-Path (Join-Path $WorkspaceDir "..")
$StageDir = Join-Path $WorkspaceDir "target\msix-stage"
$AssetsDir = Join-Path $StageDir "Assets"
$OutPath = Join-Path $WorkspaceDir $OutputDir

Write-Host "==> Building reelbrief-cli (release)..."
Push-Location $WorkspaceDir
try {
    cargo build --release --locked -p reelbrief-cli
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed" }
} finally {
    Pop-Location
}

Write-Host "==> Staging MSIX layout at $StageDir..."
if (Test-Path $StageDir) { Remove-Item -Recurse -Force $StageDir }
New-Item -ItemType Directory -Force -Path $AssetsDir | Out-Null
New-Item -ItemType Directory -Force -Path $OutPath | Out-Null

$BinaryPath = Join-Path $WorkspaceDir "target\release\reelbrief-cli.exe"
if (-not (Test-Path $BinaryPath)) {
    throw "Expected release binary not found at $BinaryPath"
}
# The tray app and everything Qt needs (this already holds LICENSE.txt, NOTICE.txt and the Qt LGPL text) ...
Copy-Item -Path (Join-Path $DesktopStage "*") -Destination $StageDir -Recurse -Force
# ... and the notes tool next to it.
Copy-Item $BinaryPath (Join-Path $StageDir "reelbrief-cli.exe")

# Stage icon assets from Resources/AppIcon.png if custom Windows Store tiles are not present.
$SourceIcon = Join-Path $RepoRoot "Resources\AppIcon.png"
$TileNames = @("StoreLogo.png", "Square44x44Logo.png", "Square150x150Logo.png", "Wide310x150Logo.png")
foreach ($tile in $TileNames) {
    $customTile = Join-Path $ScriptDir "Assets\$tile"
    if (Test-Path $customTile) {
        Copy-Item $customTile (Join-Path $AssetsDir $tile)
    } elseif (Test-Path $SourceIcon) {
        Copy-Item $SourceIcon (Join-Path $AssetsDir $tile)
    }
}

# Stamp version, arch, and optional Publisher ID into staged AppxManifest.xml.
$ManifestSrc = Join-Path $ScriptDir "AppxManifest.xml"
$ManifestDst = Join-Path $StageDir "AppxManifest.xml"
$ManifestXml = Get-Content -Raw $ManifestSrc
# Case-sensitive and whole-attribute only: a plain -replace also hit `<?xml version="1.0"` and `MinVersion="…"`.
$ManifestXml = $ManifestXml -creplace '(?<=\s)Version="[^"]+"', "Version=`"$Version`""
$ManifestXml = $ManifestXml -replace 'ProcessorArchitecture="[^"]+"', "ProcessorArchitecture=`"$Arch`""
if (-not [string]::IsNullOrWhiteSpace($Publisher)) {
    $ManifestXml = $ManifestXml -replace 'Publisher="[^"]+"', "Publisher=`"$Publisher`""
}
Set-Content -Path $ManifestDst -Value $ManifestXml -Encoding UTF8

# Locate Windows SDK makeappx.exe
$MakeAppx = Get-Command makeappx.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
if (-not $MakeAppx) {
    $SdkRoot = "${env:ProgramFiles(x86)}\Windows Kits\10\bin"
    if (Test-Path $SdkRoot) {
        $MakeAppx = Get-ChildItem -Path $SdkRoot -Filter makeappx.exe -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -like "*\x64\makeappx.exe" } |
            Sort-Object FullName -Descending |
            Select-Object -First 1 -ExpandProperty FullName
    }
}

$MsixFile = Join-Path $OutPath "ReelBrief-$Version-$Arch.msix"
if ($MakeAppx) {
    Write-Host "==> Packing MSIX via $MakeAppx..."
    & $MakeAppx pack /d $StageDir /p $MsixFile /o
    if ($LASTEXITCODE -ne 0) { throw "makeappx.exe failed with exit code $LASTEXITCODE" }
    Write-Host "==> Created $MsixFile"
} else {
    Write-Warning "makeappx.exe not found (install Windows 10/11 SDK). Staged MSIX layout is ready at $StageDir."
}
