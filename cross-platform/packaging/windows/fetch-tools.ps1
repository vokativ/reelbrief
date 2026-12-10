<#
.SYNOPSIS
    Download, verify and unpack everything the Windows package bundles next to the app: FFmpeg, whisper.cpp and the
    two speech models, plus their licence texts.

.DESCRIPTION
    Output (default cross-platform\target\bundled-tools), the folder build-msix.ps1 -ToolsDir copies into the package:
        tools\     ffmpeg.exe, ffprobe.exe and their DLLs; whisper-cli.exe and its DLLs
        models\    ggml-base.en.bin (speech to text) and ggml-silero-v5.1.2.bin (voice-activity detection)
        licenses\  FFmpeg (LGPL-3.0), whisper.cpp (MIT), Whisper and Silero VAD model notices (MIT),
                   BUNDLED-COMPONENTS.txt with the exact versions, URLs and SHA-256 of what was bundled
    reelbrief-cli.exe looks in <its folder>\tools and <its folder>\models. adb and scrcpy are not bundled.

    Every download is checked against a SHA-256 and the script stops on any mismatch:
      * whisper.cpp, the two models and the whisper.cpp licence are pinned below.
      * FFmpeg is the BtbN "LGPL shared" build (no libx264, so no GPL). BtbN publishes it under a rolling release
        tag, so its hash cannot be pinned in a file: it is checked against the checksums.sha256 published next to
        it, and recorded in BUNDLED-COMPONENTS.txt. Pass -FfmpegSha256 to pin one exact build.

    Downloads are cached (-CacheDir) and skipped when the cached file already has the expected hash, so a second
    run (or a CI run with a restored cache) only re-checks. Works in Windows PowerShell 5.1 and PowerShell 7.

.EXAMPLE
    .\fetch-tools.ps1
    .\fetch-tools.ps1 -OutDir C:\temp\bundled -FfmpegSha256 ebf8195...
#>
[CmdletBinding()]
param(
    [string]$OutDir = "",
    [string]$CacheDir = "",
    # Optional: refuse any FFmpeg zip whose SHA-256 differs (reproducible builds).
    [string]$FfmpegSha256 = "",
    # Unpack again even when the output folder is already up to date.
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"   # Windows PowerShell 5.1 downloads crawl with the progress bar on
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
Add-Type -AssemblyName System.IO.Compression.FileSystem

# ---- Pins ------------------------------------------------------------------------------------------------------
$Ffmpeg = @{
    Name      = "FFmpeg (BtbN LGPL shared build)"
    Asset     = "ffmpeg-n8.1-latest-win64-lgpl-shared-8.1.zip"
    Base      = "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest"
    Source    = "https://github.com/BtbN/FFmpeg-Builds (build scripts) and https://ffmpeg.org/download.html (source)"
}
$Whisper = @{
    Name   = "whisper.cpp b5907 (Windows x64 CPU build)"
    Asset  = "whisper-bin-x64.zip"
    Url    = "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip"
    Sha256 = "ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b"
    Source = "https://github.com/ggml-org/whisper.cpp/tree/b5907"
}
$WhisperLicense = @{
    Url    = "https://raw.githubusercontent.com/ggml-org/whisper.cpp/b5907/LICENSE"
    Sha256 = "94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d"
}
$BaseModel = @{
    Name   = "Whisper base.en model (ggml)"
    Asset  = "ggml-base.en.bin"
    Url    = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
    Sha256 = "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002"
}
$VadModel = @{
    Name   = "Silero VAD v5.1.2 model (ggml)"
    Asset  = "ggml-silero-v5.1.2.bin"
    Url    = "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin"
    Sha256 = "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf"
    Size   = 885098
}

# ---- Paths -----------------------------------------------------------------------------------------------------
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$WorkspaceDir = (Resolve-Path (Join-Path $ScriptDir "..\..")).Path
if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = Join-Path $WorkspaceDir "target\bundled-tools" }
if ([string]::IsNullOrWhiteSpace($CacheDir)) {
    $localAppData = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { [IO.Path]::GetTempPath() }
    $CacheDir = Join-Path $localAppData "ReelBrief\build-cache"
}
New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
$CacheDir = (Resolve-Path $CacheDir).Path
$OutDir = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($OutDir)) { $OutDir } else { Join-Path (Get-Location).Path $OutDir }))

# ---- Helpers ---------------------------------------------------------------------------------------------------
function Get-Sha256([string]$Path) {
    (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}

# Download $Url to $Dest unless $Dest already has $Sha256. Hash mismatch after download is fatal.
function Get-VerifiedFile([string]$Url, [string]$Dest, [string]$Sha256) {
    $Sha256 = $Sha256.ToLowerInvariant()
    if ((Test-Path -LiteralPath $Dest) -and ((Get-Sha256 $Dest) -eq $Sha256)) {
        Write-Host "  cached   $(Split-Path -Leaf $Dest)"
        return
    }
    $part = "$Dest.part"
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Write-Host "  download $Url"
            if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force }
            Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $part
            break
        } catch {
            if ($attempt -eq 3) { throw "Download failed: $Url`n$($_.Exception.Message)" }
            Write-Warning "Download attempt $attempt failed ($($_.Exception.Message)); retrying"
            Start-Sleep -Seconds (3 * $attempt)
        }
    }
    $actual = Get-Sha256 $part
    if ($actual -ne $Sha256) {
        Remove-Item -LiteralPath $part -Force
        throw "SHA-256 mismatch for $Url`n  expected $Sha256`n  actual   $actual"
    }
    Move-Item -LiteralPath $part -Destination $Dest -Force
}

# Copy the zip entries whose full name matches $Pattern into $DestDir, flat (no sub-folders).
function Expand-ZipFlat([string]$Zip, [string]$Pattern, [string]$DestDir) {
    New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        $count = 0
        foreach ($entry in $archive.Entries) {
            if ($entry.Name -and ($entry.FullName -match $Pattern)) {
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $DestDir $entry.Name), $true)
                $count++
            }
        }
    } finally {
        $archive.Dispose()
    }
    if ($count -eq 0) { throw "No file matching '$Pattern' in $Zip" }
}

# ---- FFmpeg: expected hash comes from the release's checksums file -------------------------------------------------
Write-Host "==> FFmpeg"
$checksumsFile = Join-Path $CacheDir "ffmpeg-checksums.sha256"
$checksumsPart = "$checksumsFile.part"
Invoke-WebRequest -UseBasicParsing -Uri "$($Ffmpeg.Base)/checksums.sha256" -OutFile $checksumsPart
Move-Item -LiteralPath $checksumsPart -Destination $checksumsFile -Force
$ffmpegSha = $null
foreach ($line in Get-Content -LiteralPath $checksumsFile) {
    if ($line -match '^([0-9a-fA-F]{64})\s+\*?(\S+)\s*$' -and $Matches[2] -eq $Ffmpeg.Asset) { $ffmpegSha = $Matches[1].ToLowerInvariant(); break }
}
if (-not $ffmpegSha) { throw "$($Ffmpeg.Asset) is not listed in $($Ffmpeg.Base)/checksums.sha256 (BtbN renamed or retired it; update `$Ffmpeg in fetch-tools.ps1)" }
if ($FfmpegSha256 -and ($FfmpegSha256.ToLowerInvariant() -ne $ffmpegSha)) {
    throw "FFmpeg build changed: -FfmpegSha256 is $FfmpegSha256 but the release now publishes $ffmpegSha"
}
$ffmpegZip = Join-Path $CacheDir $Ffmpeg.Asset
Get-VerifiedFile "$($Ffmpeg.Base)/$($Ffmpeg.Asset)" $ffmpegZip $ffmpegSha

# ---- whisper.cpp, models, licence ----------------------------------------------------------------------------------
Write-Host "==> whisper.cpp and models"
$whisperZip = Join-Path $CacheDir "whisper.cpp-b5907-$($Whisper.Asset)"
Get-VerifiedFile $Whisper.Url $whisperZip $Whisper.Sha256
$whisperLicenseFile = Join-Path $CacheDir "whisper.cpp-b5907-LICENSE"
Get-VerifiedFile $WhisperLicense.Url $whisperLicenseFile $WhisperLicense.Sha256
$baseModelFile = Join-Path $CacheDir $BaseModel.Asset
Get-VerifiedFile $BaseModel.Url $baseModelFile $BaseModel.Sha256
$vadModelFile = Join-Path $CacheDir $VadModel.Asset
Get-VerifiedFile $VadModel.Url $vadModelFile $VadModel.Sha256
if ((Get-Item -LiteralPath $vadModelFile).Length -ne $VadModel.Size) { throw "$($VadModel.Asset) has an unexpected size" }

# ---- Unpack ------------------------------------------------------------------------------------------------------
# What went into the output folder; the folder is rebuilt only when this changes.
$stamp = "ffmpeg=$ffmpegSha whisper=$($Whisper.Sha256) base=$($BaseModel.Sha256) vad=$($VadModel.Sha256) license=$($WhisperLicense.Sha256) layout=1"
$stampFile = Join-Path $OutDir ".fetch-tools-stamp"
$upToDate = (-not $Force) -and (Test-Path -LiteralPath $stampFile) -and ((Get-Content -Raw -LiteralPath $stampFile).Trim() -eq $stamp) `
    -and (Test-Path -LiteralPath (Join-Path $OutDir "tools\ffmpeg.exe")) -and (Test-Path -LiteralPath (Join-Path $OutDir "tools\whisper-cli.exe")) `
    -and (Test-Path -LiteralPath (Join-Path $OutDir "models\$($BaseModel.Asset)")) -and (Test-Path -LiteralPath (Join-Path $OutDir "models\$($VadModel.Asset)"))
if ($upToDate) {
    Write-Host "==> $OutDir is up to date"
} else {
    Write-Host "==> Unpacking into $OutDir"
    foreach ($sub in "tools", "models", "licenses") {
        $p = Join-Path $OutDir $sub
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
    if (Test-Path -LiteralPath $stampFile) { Remove-Item -LiteralPath $stampFile -Force }
    $toolsOut = Join-Path $OutDir "tools"
    $modelsOut = Join-Path $OutDir "models"
    $licensesOut = Join-Path $OutDir "licenses"
    New-Item -ItemType Directory -Force -Path $toolsOut, $modelsOut, $licensesOut | Out-Null

    # ffmpeg and ffprobe plus the shared libraries they load; ffplay and the docs stay behind.
    Expand-ZipFlat $ffmpegZip '(^|/)bin/(ffmpeg\.exe|ffprobe\.exe|[^/]+\.dll)$' $toolsOut
    Expand-ZipFlat $ffmpegZip '^[^/]+/LICENSE\.txt$' $licensesOut
    Move-Item -LiteralPath (Join-Path $licensesOut "LICENSE.txt") -Destination (Join-Path $licensesOut "FFmpeg-LGPL-3.0.txt") -Force

    # whisper-cli and the DLLs it loads: whisper, ggml and the ggml CPU backends (picked at run time to match the
    # CPU). SDL2 and llama belong to the demo programs.
    Expand-ZipFlat $whisperZip '(^|/)(whisper-cli\.exe|whisper\.dll|ggml[^/]*\.dll)$' $toolsOut
    Copy-Item -LiteralPath $whisperLicenseFile -Destination (Join-Path $licensesOut "whisper.cpp-MIT.txt")

    Copy-Item -LiteralPath $baseModelFile -Destination $modelsOut
    Copy-Item -LiteralPath $vadModelFile -Destination $modelsOut

    # The model files carry no licence text of their own: their notices are written here.
    $mit = @'
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
'@
    $modelNotice = @"
Speech models bundled in models\

ggml-base.en.bin
  OpenAI Whisper "base.en" weights, converted to the ggml format by the whisper.cpp project.
  Source: https://huggingface.co/ggerganov/whisper.cpp  (original model: https://github.com/openai/whisper)

  MIT License

  Copyright (c) 2022 OpenAI

ggml-silero-v5.1.2.bin
  Silero VAD v5.1.2 voice-activity-detection model, converted to the ggml format by the ggml-org project.
  Source: https://huggingface.co/ggml-org/whisper-vad  (original model: https://github.com/snakers4/silero-vad)

  MIT License

  Copyright (c) 2020-present Silero Team

Both models are licensed under the MIT License:

$mit
"@
    # Plain LF text with no BOM, the same on both PowerShell editions.
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $licensesOut "Speech-models-MIT.txt"), ($modelNotice -replace "`r`n", "`n"), $utf8)

    $summary = @"
Components bundled with ReelBrief for Windows (generated by fetch-tools.ps1)

$($Ffmpeg.Name)
  File:    $($Ffmpeg.Asset)
  URL:     $($Ffmpeg.Base)/$($Ffmpeg.Asset)
  SHA-256: $ffmpegSha
  Licence: GNU LGPL 3.0, licenses\FFmpeg-LGPL-3.0.txt (a build without libx264 and other GPL parts)
  Source:  $($Ffmpeg.Source)
  Used as separate programs (tools\ffmpeg.exe, tools\ffprobe.exe) with their DLLs next to them.

$($Whisper.Name)
  File:    $($Whisper.Asset)
  URL:     $($Whisper.Url)
  SHA-256: $($Whisper.Sha256)
  Licence: MIT, licenses\whisper.cpp-MIT.txt
  Source:  $($Whisper.Source)

$($BaseModel.Name)
  URL:     $($BaseModel.Url)
  SHA-256: $($BaseModel.Sha256)
  Licence: MIT, licenses\Speech-models-MIT.txt

$($VadModel.Name)
  URL:     $($VadModel.Url)
  SHA-256: $($VadModel.Sha256)
  Licence: MIT, licenses\Speech-models-MIT.txt
"@
    [IO.File]::WriteAllText((Join-Path $licensesOut "BUNDLED-COMPONENTS.txt"), ($summary -replace "`r`n", "`n"), $utf8)

    [IO.File]::WriteAllText($stampFile, $stamp, $utf8)
}

Write-Host "==> Bundled components in $OutDir"
Get-ChildItem -LiteralPath $OutDir -Recurse -File | Where-Object { $_.Name -ne ".fetch-tools-stamp" } |
    ForEach-Object { "{0,12:N0}  {1}" -f $_.Length, $_.FullName.Substring($OutDir.Length + 1) } | Write-Host
Write-Host "FFmpeg SHA-256: $ffmpegSha"
