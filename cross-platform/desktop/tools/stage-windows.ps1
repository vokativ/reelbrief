<#
.SYNOPSIS
    Stage the Windows desktop app: reelbrief-desktop.exe plus every Qt DLL, plugin and QML module it needs
    (windeployqt), the offscreen platform plugin (used by --screenshot) and the licence texts.

.DESCRIPTION
    Shared by CI (.github/workflows/desktop.yml, which also smoke-tests the folder) and by MSIX packaging
    (cross-platform/packaging/windows/build-msix.ps1 -DesktopStage). Needs a finished build of
    reelbrief-desktop.exe, windeployqt on PATH, and QT_ROOT_DIR (or -QtRoot) pointing at the Qt kit
    that built it.

.EXAMPLE
    .\tools\stage-windows.ps1 -BuildDir build -OutDir stage
#>
[CmdletBinding()]
param(
    [string]$BuildDir = "build",
    [string]$OutDir = "stage",
    [string]$QtRoot = $env:QT_ROOT_DIR
)

$ErrorActionPreference = "Stop"

$ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$DesktopDir = Resolve-Path (Join-Path $ToolsDir "..")
$RepoRoot = Resolve-Path (Join-Path $DesktopDir "..\..")

if ([string]::IsNullOrWhiteSpace($QtRoot)) { throw "QT_ROOT_DIR is not set; pass -QtRoot <Qt kit folder, e.g. C:\Qt\6.8.3\msvc2022_64>" }
$Exe = Join-Path $BuildDir "reelbrief-desktop.exe"
if (-not (Test-Path $Exe)) { throw "$Exe not found; build reelbrief-desktop first" }

New-Item -ItemType Directory -Force $OutDir | Out-Null
Copy-Item $Exe $OutDir

# The ReelBrief QML module itself is linked in statically; --qmlimport lets the scanner resolve it.
windeployqt --release --no-translations --no-opengl-sw --compiler-runtime `
    --qmldir (Join-Path $DesktopDir "src\qml") --qmlimport $BuildDir (Join-Path $OutDir "reelbrief-desktop.exe")
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed ($LASTEXITCODE)" }

# --screenshot forces the offscreen platform, so it ships with the app (windeployqt only picks the platform
# plugins a desktop session needs).
New-Item -ItemType Directory -Force (Join-Path $OutDir "platforms") | Out-Null
Copy-Item (Join-Path $QtRoot "plugins\platforms\qoffscreen.dll") (Join-Path $OutDir "platforms")

# The licence texts travel with the app (Apache-2.0 asks for LICENSE and NOTICE; the LGPL-3.0 text goes with
# the Qt DLLs, which stay separate files).
Copy-Item (Join-Path $RepoRoot "LICENSE") (Join-Path $OutDir "LICENSE.txt")
Copy-Item (Join-Path $RepoRoot "NOTICE") (Join-Path $OutDir "NOTICE.txt")
$lgpl = $null
foreach ($name in 'LGPL-3.0-only.txt', 'LICENSE.LGPL3') {
    $lgpl = Get-ChildItem -Path (Join-Path $QtRoot '..\..') -Filter $name -Recurse -Depth 4 -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($lgpl) { break }
}
$LgplOut = Join-Path $OutDir "Qt-LGPL-3.0.txt"
if ($lgpl) {
    Copy-Item $lgpl.FullName $LgplOut
} else {
    Invoke-WebRequest -UseBasicParsing -Uri 'https://www.gnu.org/licenses/lgpl-3.0.txt' -OutFile $LgplOut
}
if (-not (Test-Path $LgplOut) -or (Get-Item $LgplOut).Length -lt 1000) { throw 'could not stage the Qt LGPL-3.0 text' }

Get-ChildItem $OutDir | Select-Object Name, Length | Format-Table | Out-String | Write-Host
