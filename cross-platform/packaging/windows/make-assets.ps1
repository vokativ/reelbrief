<#
.SYNOPSIS
    Generate the MSIX tile and logo PNGs (every scale and target size) from Resources\AppIcon.png.

.DESCRIPTION
    Writes into packaging\windows\Assets (the PNGs are committed; run this only when the icon changes):
      Square44x44Logo / Square150x150Logo / Wide310x150Logo / StoreLogo   .scale-100 / 125 / 150 / 200 / 400
      Square44x44Logo.targetsize-16 / 24 / 32 / 48 / 256   and   ..._altform-unplated
    plus the unscaled base names the manifest refers to (Square44x44Logo.png etc.). Any file of 204800 bytes or more is
    left out (the Store rejects it; in practice the scale-400 variants of the 150x150 and wide tiles). build-msix.ps1 runs
    makepri so Windows picks the right file for the display scale.

    The look is the existing one: the app icon on a transparent background, centred, with the same margin
    (80% of the tile's short side; the wide tile uses 64% of its height). Taskbar icons ("unplated") fill the tile.
    Works in Windows PowerShell 5.1 and PowerShell 7 (System.Drawing, Windows only).

.EXAMPLE
    .\make-assets.ps1
#>
[CmdletBinding()]
param(
    [string]$SourceIcon = "",
    [string]$OutDir = ""
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($SourceIcon)) { $SourceIcon = Join-Path $ScriptDir "..\..\..\Resources\AppIcon.png" }
if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = Join-Path $ScriptDir "Assets" }
if (-not (Test-Path $SourceIcon)) { throw "Source icon not found: $SourceIcon" }
$SourceIcon = (Resolve-Path $SourceIcon).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

# Crop the source to its visible pixels so the margin below is the only margin (the artwork itself may carry some).
$src = New-Object System.Drawing.Bitmap $SourceIcon
$rect = New-Object System.Drawing.Rectangle 0, 0, $src.Width, $src.Height
$data = $src.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
try {
    $bytes = New-Object byte[] ($data.Stride * $src.Height)
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
    $stride = $data.Stride
} finally {
    $src.UnlockBits($data)
}
$x0 = $src.Width; $y0 = $src.Height; $x1 = -1; $y1 = -1
for ($y = 0; $y -lt $src.Height; $y++) {
    $row = $y * $stride
    for ($x = 0; $x -lt $src.Width; $x++) {
        if ($bytes[$row + $x * 4 + 3] -gt 32) {
            if ($x -lt $x0) { $x0 = $x }
            if ($x -gt $x1) { $x1 = $x }
            if ($y -lt $y0) { $y0 = $y }
            if ($y -gt $y1) { $y1 = $y }
        }
    }
}
if ($x1 -lt 0) { throw "Source icon is fully transparent: $SourceIcon" }
$crop = New-Object System.Drawing.Rectangle $x0, $y0, ($x1 - $x0 + 1), ($y1 - $y0 + 1)

$MaxBytes = 204800

function New-Tile {
    param([string]$Name, [int]$Width, [int]$Height, [double]$Fill)
    $bmp = New-Object System.Drawing.Bitmap $Width, $Height, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.Clear([System.Drawing.Color]::Transparent)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
        $side = [Math]::Round([Math]::Min($Width, $Height) * $Fill)
        $dest = New-Object System.Drawing.Rectangle ([int][Math]::Round(($Width - $side) / 2)), ([int][Math]::Round(($Height - $side) / 2)), ([int]$side), ([int]$side)
        # TileFlipXY + a clamped wrap mode stop the bicubic filter from bleeding the transparent border inwards.
        $attrs = New-Object System.Drawing.Imaging.ImageAttributes
        $attrs.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
        $g.DrawImage($src, $dest, $crop.X, $crop.Y, $crop.Width, $crop.Height, [System.Drawing.GraphicsUnit]::Pixel, $attrs)
        $attrs.Dispose()
    } finally {
        $g.Dispose()
    }
    $path = Join-Path $OutDir $Name
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    # The Store (WACK "App resources") rejects any image of 204800 bytes or more. The big scale-400 tiles of this
    # artwork do not compress below that; Windows then scales the scale-200 file up for them.
    $bytes = (Get-Item -LiteralPath $path).Length
    if ($bytes -ge $MaxBytes) {
        Remove-Item -LiteralPath $path
        Write-Host ("  {0,-48} {1}x{2}  skipped: {3} bytes is over the {4}-byte Store limit" -f $Name, $Width, $Height, $bytes, $MaxBytes)
        return
    }
    Write-Host ("  {0,-48} {1}x{2}  {3} bytes" -f $Name, $Width, $Height, $bytes)
}

$scales = @(100, 125, 150, 200, 400)

# name, base width, base height, fill (share of the short side the icon occupies)
$tiles = @(
    @{ Name = "Square44x44Logo";    W = 44;  H = 44;  Fill = 0.82 },
    @{ Name = "Square150x150Logo";  W = 150; H = 150; Fill = 0.80 },
    @{ Name = "Wide310x150Logo";    W = 310; H = 150; Fill = 0.64 },
    @{ Name = "StoreLogo";          W = 50;  H = 50;  Fill = 0.80 }
)
foreach ($t in $tiles) {
    New-Tile "$($t.Name).png" $t.W $t.H $t.Fill
    foreach ($s in $scales) {
        $w = [int][Math]::Round($t.W * $s / 100.0, [MidpointRounding]::AwayFromZero)
        $h = [int][Math]::Round($t.H * $s / 100.0, [MidpointRounding]::AwayFromZero)
        New-Tile "$($t.Name).scale-$s.png" $w $h $t.Fill
    }
}

# App-list, taskbar and title-bar icons. The plain variants sit on the accent-coloured plate, so they keep a margin;
# the unplated ones are drawn straight on the taskbar and fill their square.
foreach ($size in 16, 24, 32, 48, 256) {
    New-Tile "Square44x44Logo.targetsize-$size.png" $size $size 0.88
    New-Tile "Square44x44Logo.targetsize-${size}_altform-unplated.png" $size $size 1.0
}

$src.Dispose()
Write-Host "==> Assets written to $OutDir"
