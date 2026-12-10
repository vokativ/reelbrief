<#
.SYNOPSIS
    Stage the Windows desktop app: reelbrief-desktop.exe plus every Qt DLL, plugin (including Qt Multimedia's) and
    QML module it needs (windeployqt), the Visual C++ runtime DLLs, the offscreen platform plugin (used by
    --screenshot) and the licence texts.

.DESCRIPTION
    Shared by CI (.github/workflows/desktop.yml, which also smoke-tests the folder) and by MSIX packaging
    (cross-platform/packaging/windows/build-msix.ps1 -DesktopStage). Needs a finished build of
    reelbrief-desktop.exe, windeployqt on PATH, and QT_ROOT_DIR (or -QtRoot) pointing at the Qt kit
    that built it. The runtime DLLs come from the Visual Studio redistributable folder (found with vswhere), so the
    staged folder, and the package made from it, runs on a PC that has no Visual C++ redistributable installed.

    -CliExe copies reelbrief-cli.exe into the stage too (build-msix.ps1 adds its own, so it is optional there).

.EXAMPLE
    .\tools\stage-windows.ps1 -BuildDir build -OutDir stage
#>
[CmdletBinding()]
param(
    [string]$BuildDir = "build",
    [string]$OutDir = "stage",
    [string]$QtRoot = $env:QT_ROOT_DIR,
    [string]$CliExe = ""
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

# The ReelBrief QML module itself is linked in statically; --qmlimport lets the scanner resolve it. No
# --compiler-runtime: under Qt 6 it only copies the 25 MB vc_redist installer; the runtime DLLs are copied below.
windeployqt --release --no-translations --no-opengl-sw `
    --qmldir (Join-Path $DesktopDir "src\qml") --qmlimport $BuildDir (Join-Path $OutDir "reelbrief-desktop.exe")
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed ($LASTEXITCODE)" }
Get-ChildItem $OutDir -Filter "vc_redist*.exe" -ErrorAction SilentlyContinue | Remove-Item -Force

# Qt Multimedia (the phone-mode microphone) needs a backend plugin at run time. windeployqt deploys it for an
# app that links Qt6Multimedia; make sure, because a missing one only shows up as "no audio input" on a user's PC.
$mmPlugins = Join-Path $OutDir "multimedia"
if (-not (Get-ChildItem $mmPlugins -Filter "*.dll" -ErrorAction SilentlyContinue)) {
    New-Item -ItemType Directory -Force $mmPlugins | Out-Null
    Copy-Item (Join-Path $QtRoot "plugins\multimedia\*.dll") $mmPlugins
}
if (-not (Get-ChildItem $mmPlugins -Filter "*.dll" -ErrorAction SilentlyContinue)) { throw "no Qt Multimedia plugin in $mmPlugins; install the Qt Multimedia module (install-qt-action: modules: qtmultimedia)" }
# Qt's FFmpeg backend loads its own libav* copies from Qt's bin folder.
if ((Test-Path (Join-Path $mmPlugins "ffmpegmediaplugin.dll")) -and -not (Get-ChildItem $OutDir -Filter "avcodec-*.dll")) {
    Get-ChildItem (Join-Path $QtRoot "bin") -File | Where-Object { $_.Name -match '^(avcodec|avformat|avutil|swresample|swscale)-\d+\.dll$' } |
        Copy-Item -Destination $OutDir
    if (-not (Get-ChildItem $OutDir -Filter "avcodec-*.dll")) { throw "Qt's FFmpeg media plugin is staged but its libav DLLs were not found in $QtRoot\bin" }
}

# Visual C++ runtime next to the exe, from the Visual Studio redistributable folder:
# <VS>\VC\Redist\MSVC\<version>\x64\Microsoft.VC14x.CRT. Qt, the app and the bundled whisper.cpp are built with it.
$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { throw "vswhere.exe not found: install Visual Studio 2022 (or its Build Tools) with the C++ workload" }
$vsRoots = @(& $vswhere -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath)
$crtDir = $null
foreach ($root in $vsRoots) {
    $found = Get-ChildItem -Path (Join-Path $root "VC\Redist\MSVC\*\x64\Microsoft.VC14*.CRT") -Directory -ErrorAction SilentlyContinue |
        Sort-Object { try { [version]$_.Parent.Parent.Name } catch { [version]"0.0" } }, Name -Descending | Select-Object -First 1
    if ($found) { $crtDir = $found.FullName; break }
}
if (-not $crtDir) { throw "No VC\Redist\MSVC\*\x64\Microsoft.VC14*.CRT folder found under Visual Studio ($($vsRoots -join ', '))" }
Write-Host "Visual C++ runtime from $crtDir"
foreach ($pattern in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140*.dll', 'concrt140.dll') {
    $files = @(Get-ChildItem -Path $crtDir -Filter $pattern -File)
    if ($files.Count -eq 0) { throw "$pattern not found in $crtDir" }
    $files | Copy-Item -Destination $OutDir -Force
}

if ($CliExe) {
    if (-not (Test-Path $CliExe)) { throw "-CliExe '$CliExe' not found" }
    Copy-Item $CliExe (Join-Path $OutDir "reelbrief-cli.exe") -Force
}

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
