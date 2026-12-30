<#
.SYNOPSIS
    Multi-round live MSIX install / uninstall / upgrade / permission E2E verification for ReelBrief on Windows.

.DESCRIPTION
    Mirrors scripts/e2e-install-test-macos.sh and scripts/e2e-install-test-linux.sh (see docs/DESKTOP_SETUP_TESTING.md).
    Exercises the real signed MSIX package using DPI-aware full + cropped desktop screenshots, named-pipe control,
    and real Windows microphone privacy probes (--mic-probe).

    Safety:
    - NEVER runs Remove-AppxPackage on the user's real NemanjaG.ReelBrief package (Round 0 only tests in-place upgrade
      and read-only probes).
    - All destructive fresh-install / uninstall / first-run PromptRequired checks run against a throwaway
      -PermTestMsix package (NemanjaG.ReelBriefPermTest) that is uninstalled in finally.
    - Backs up and restores user preferences (HKCU:\Software\ReelBrief, %APPDATA%\ReelBrief, LocalCache\Roaming)
      in a finally block. Never edits Windows ConsentStore.

.EXAMPLE
    .\scripts\e2e-install-test-windows.ps1 `
        -MsixPath .\cross-platform\dist\ReelBrief-1.2.0.0-x64.msix `
        -PermTestMsix .\cross-platform\dist\ReelBriefPermTest-1.2.0.0-x64.msix
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$MsixPath,
    [string]$PermTestMsix = "",
    [string]$OutDir = "",
    [string]$PackageName = "NemanjaG.ReelBrief",
    [string]$ExpectedVersion = "1.2.0.0"
)

$ErrorActionPreference = "Stop"

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Win32E2E {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    public static readonly IntPtr HWND_NOTOPMOST = new IntPtr(-2);
    public const uint SWP_NOMOVE = 0x0002;
    public const uint SWP_NOSIZE = 0x0001;
    public const uint WM_CLOSE = 0x0010;
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

# Enable DPI awareness BEFORE loading Screen bounds so CopyFromScreen captures the full physical desktop (e.g. 3840x2160).
[Win32E2E]::SetProcessDPIAware() | Out-Null

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (-not (Test-Path -LiteralPath $MsixPath)) {
    throw "MSIX not found: $MsixPath"
}
$MsixPath = (Resolve-Path -LiteralPath $MsixPath).Path
if ($PermTestMsix -and -not (Test-Path -LiteralPath $PermTestMsix)) {
    throw "PermTest MSIX not found: $PermTestMsix"
}
if ($PermTestMsix) { $PermTestMsix = (Resolve-Path -LiteralPath $PermTestMsix).Path }

if (-not $OutDir) {
    $OutDir = Join-Path $env:TEMP ("reelbrief-e2e-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$BackupDir = Join-Path $OutDir "prefs-backup"
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
$Log = New-Object System.Collections.Generic.List[string]
$Failures = New-Object System.Collections.Generic.List[string]

function Step([string]$Msg) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $Msg"
    Write-Host $line
    $Log.Add($line)
}

function Fail([string]$Msg) {
    $line = "FAIL: $Msg"
    Write-Host $line -ForegroundColor Red
    $Failures.Add($Msg)
    $Log.Add($line)
}

function Assert-True([bool]$Condition, [string]$Description) {
    if ($Condition) {
        Step "PASS: $Description"
    } else {
        Fail $Description
    }
}

function Get-ReelBriefProcesses {
    @(Get-Process -Name "reelbrief-desktop" -ErrorAction SilentlyContinue)
}

function Save-Screenshot([string]$Name, [IntPtr]$CropHwnd = [IntPtr]::Zero) {
    $path = Join-Path $OutDir "$Name.png"
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap($b.Width, $b.Height)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    Step "Saved screenshot ($($b.Width)x$($b.Height)): $path"

    if ($CropHwnd -ne [IntPtr]::Zero) {
        $rect = New-Object Win32E2E+RECT
        if ([Win32E2E]::GetWindowRect($CropHwnd, [ref]$rect)) {
            $x = [Math]::Max(0, $rect.Left - 8)
            $y = [Math]::Max(0, $rect.Top - 8)
            $r = [Math]::Min($b.Width, $rect.Right + 8)
            $bt = [Math]::Min($b.Height, $rect.Bottom + 8)
            $w = $r - $x
            $h = $bt - $y
            if ($w -gt 20 -and $h -gt 20) {
                $cropPath = Join-Path $OutDir "$Name-crop.png"
                $cropRect = New-Object System.Drawing.Rectangle($x, $y, $w, $h)
                $crop = $bmp.Clone($cropRect, $bmp.PixelFormat)
                $crop.Save($cropPath, [System.Drawing.Imaging.ImageFormat]::Png)
                $crop.Dispose()
                Step "Saved cropped window screenshot (${w}x${h}): $cropPath"
            }
        }
    }
    $g.Dispose()
    $bmp.Dispose()
    return $path
}

function Bring-WindowToTop([IntPtr]$Hwnd) {
    if ($Hwnd -eq [IntPtr]::Zero) { return }
    [Win32E2E]::ShowWindow($Hwnd, 9) | Out-Null
    [Win32E2E]::SetWindowPos($Hwnd, [Win32E2E]::HWND_TOPMOST, 0, 0, 0, 0, [Win32E2E]::SWP_NOMOVE -bor [Win32E2E]::SWP_NOSIZE) | Out-Null
    [Win32E2E]::SetForegroundWindow($Hwnd) | Out-Null
    Start-Sleep -Milliseconds 400
}

function Release-WindowTop([IntPtr]$Hwnd) {
    if ($Hwnd -eq [IntPtr]::Zero) { return }
    [Win32E2E]::SetWindowPos($Hwnd, [Win32E2E]::HWND_NOTOPMOST, 0, 0, 0, 0, [Win32E2E]::SWP_NOMOVE -bor [Win32E2E]::SWP_NOSIZE) | Out-Null
}

function Send-PipeCommand([string]$Command, [int]$TimeoutMs = 3000) {
    $pipe = New-Object System.IO.Pipes.NamedPipeClientStream(".", "reelbrief", [System.IO.Pipes.PipeDirection]::InOut)
    try {
        $pipe.Connect($TimeoutMs)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes("$Command`n")
        $pipe.Write($bytes, 0, $bytes.Length)
        $pipe.Flush()
        $reader = New-Object System.IO.StreamReader($pipe, [System.Text.Encoding]::UTF8)
        return $reader.ReadLine()
    } finally {
        $pipe.Dispose()
    }
}

function Stop-ReelBrief([int]$WaitMs = 4000) {
    $procs = Get-ReelBriefProcesses
    if ($procs.Count -eq 0) { return }
    try {
        $reply = Send-PipeCommand "quit"
        if ($reply -match '^ok') {
            Start-Sleep -Milliseconds 1500
        }
    } catch {}
    $procs = Get-ReelBriefProcesses
    if ($procs.Count -gt 0) {
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 800
    }
    $deadline = (Get-Date).AddMilliseconds($WaitMs)
    while ((Get-ReelBriefProcesses).Count -gt 0 -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 200
    }
}

function Get-TopLevelWindows([int[]]$ProcessIds) {
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $children = $root.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)
    $result = @()
    foreach ($el in $children) {
        try {
            if ($ProcessIds -contains $el.Current.ProcessId) {
                $result += $el
            }
        } catch {}
    }
    return $result
}

function Wait-ForWindowTitle([string]$TitleRegex, [int]$TimeoutSec = 10) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $pids = @(Get-ReelBriefProcesses | ForEach-Object { $_.Id })
        if ($pids.Count -gt 0) {
            foreach ($w in (Get-TopLevelWindows -ProcessIds $pids)) {
                try {
                    if ($w.Current.Name -match $TitleRegex -and -not $w.Current.IsOffscreen) {
                        return $w
                    }
                } catch {}
            }
        }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

function Launch-PackagedApp([string]$PkgName = $PackageName) {
    $pkg = Get-AppxPackage -Name $PkgName -ErrorAction Stop
    $aumid = "$($pkg.PackageFamilyName)!ReelBrief"
    Start-Process -FilePath "explorer.exe" -ArgumentList "shell:AppsFolder\$aumid"
}

function Run-MicProbe([string]$PkgName = $PackageName, [string]$OutFile = "") {
    $pkg = Get-AppxPackage -Name $PkgName -ErrorAction Stop
    if (-not $OutFile) {
        $OutFile = Join-Path $OutDir ("mic-probe-" + $PkgName + ".json")
    }
    Remove-Item -LiteralPath $OutFile -ErrorAction SilentlyContinue
    $exe = Join-Path $pkg.InstallLocation "reelbrief-desktop.exe"
    # Pass path unquoted (Invoke-CommandInDesktopPackage mangles nested quotes).
    Invoke-CommandInDesktopPackage -PackageFamilyName $pkg.PackageFamilyName -AppId "ReelBrief" -Command $exe -Args "--mic-probe $OutFile" | Out-Null
    $deadline = (Get-Date).AddSeconds(10)
    while (-not (Test-Path -LiteralPath $OutFile) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 200
    }
    if (-not (Test-Path -LiteralPath $OutFile)) {
        return $null
    }
    return (Get-Content -LiteralPath $OutFile -Raw | ConvertFrom-Json)
}

function Backup-Prefs([string]$TargetPackage = $PackageName) {
    Step "Backing up user preferences..."
    if (Test-Path "HKCU:\Software\ReelBrief") {
        & reg.exe export "HKCU\Software\ReelBrief" (Join-Path $BackupDir "hkcu-reelbrief.reg") /y | Out-Null
    }
    $roaming = Join-Path $env:APPDATA "ReelBrief"
    if (Test-Path $roaming) {
        Copy-Item -Path $roaming -Destination (Join-Path $BackupDir "roaming-reelbrief") -Recurse -Force
    }
    $pkg = Get-AppxPackage -Name $TargetPackage -ErrorAction SilentlyContinue
    if ($pkg) {
        $pkgRoaming = Join-Path $env:LOCALAPPDATA "Packages\$($pkg.PackageFamilyName)\LocalCache\Roaming\ReelBrief"
        if (Test-Path $pkgRoaming) {
            Copy-Item -Path $pkgRoaming -Destination (Join-Path $BackupDir "pkg-roaming-reelbrief") -Recurse -Force
        }
    }
}

function Restore-Prefs([string]$TargetPackage = $PackageName) {
    Step "Restoring backed-up user preferences..."
    Remove-Item -Path "HKCU:\Software\ReelBrief" -Recurse -Force -ErrorAction SilentlyContinue
    $reg = Join-Path $BackupDir "hkcu-reelbrief.reg"
    if (Test-Path $reg) {
        & reg.exe import $reg | Out-Null
    }
    $roaming = Join-Path $env:APPDATA "ReelBrief"
    Remove-Item -Path $roaming -Recurse -Force -ErrorAction SilentlyContinue
    $roamingBak = Join-Path $BackupDir "roaming-reelbrief"
    if (Test-Path $roamingBak) {
        Copy-Item -Path $roamingBak -Destination $roaming -Recurse -Force
    }
    $pkg = Get-AppxPackage -Name $TargetPackage -ErrorAction SilentlyContinue
    $pkgRoamingBak = Join-Path $BackupDir "pkg-roaming-reelbrief"
    if ($pkg -and (Test-Path $pkgRoamingBak)) {
        $dest = Join-Path $env:LOCALAPPDATA "Packages\$($pkg.PackageFamilyName)\LocalCache\Roaming\ReelBrief"
        Remove-Item -Path $dest -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
        Copy-Item -Path $pkgRoamingBak -Destination $dest -Recurse -Force
    }
}

try {
    Stop-ReelBrief
    Backup-Prefs

    # ---- Round 0: Real package NemanjaG.ReelBrief (in-place upgrade/reinstall ONLY, never remove!) ----
    Step "=== Round 0: Real package ($PackageName) in-place check ==="
    $existing = Get-AppxPackage -Name $PackageName -ErrorAction SilentlyContinue
    Assert-True ($null -ne $existing) "$PackageName is installed"
    if ($existing) {
        if ($existing.Version -ne $ExpectedVersion) {
            Step "Upgrading $PackageName in place from $($existing.Version) to $ExpectedVersion..."
            Add-AppxPackage -Path $MsixPath
        } else {
            Step "Re-applying $PackageName $ExpectedVersion in place (repeatability check)..."
            Add-AppxPackage -Path $MsixPath -ForceApplicationShutdown
        }
        $pkg = Get-AppxPackage -Name $PackageName -ErrorAction Stop
        Assert-True ($pkg.Version -eq $ExpectedVersion) "Installed version is $ExpectedVersion (got $($pkg.Version))"

        $cliVer = (& reelbrief-cli --version 2>&1) | Out-String
        Assert-True ($cliVer -match "1\.2\.0") "reelbrief-cli execution alias reports 1.2.0 (got '$($cliVer.Trim())')"
        $doc = (& reelbrief-cli doctor --json 2>&1) | Out-String | ConvertFrom-Json
        Assert-True ($doc.ready -eq $true) "Installed reelbrief-cli doctor reports ready=true"
        Assert-True ($doc.androidReady -eq $true) "Installed reelbrief-cli doctor reports androidReady=true"

        $realProbe = Run-MicProbe -PkgName $PackageName
        Assert-True ($null -ne $realProbe) "Real MSIX --mic-probe produced JSON"
        if ($realProbe) {
            Step "Real MSIX mic-probe: $($realProbe | ConvertTo-Json -Compress)"
            Assert-True ($realProbe.supported -eq $true -and $realProbe.packaged -eq $true) "Real MSIX mic-probe ran inside package identity ($($realProbe.packageFamilyName))"
        }

        Launch-PackagedApp -PkgName $PackageName
        $panel0 = Wait-ForWindowTitle -TitleRegex "^ReelBrief$" -TimeoutSec 12
        Assert-True ($null -ne $panel0) "Real MSIX opened main panel on launch"
        if ($panel0) {
            $hwnd0 = [IntPtr]$panel0.Current.NativeWindowHandle
            Bring-WindowToTop $hwnd0
            Save-Screenshot "round0-real-msix-panel" $hwnd0 | Out-Null
            Release-WindowTop $hwnd0
        }
        $status0 = Send-PipeCommand "status"
        Assert-True ($status0 -match "^ok idle") "Named pipe --status replies 'ok idle' (got '$status0')"

        # Second-instance launch IPC check.
        Send-PipeCommand "panel" | Out-Null
        Start-Sleep -Milliseconds 600
        Launch-PackagedApp -PkgName $PackageName
        Start-Sleep -Milliseconds 1200
        Assert-True ((Get-ReelBriefProcesses).Count -eq 1) "Second-instance launch kept exactly 1 process"
        $panel0b = Wait-ForWindowTitle -TitleRegex "^ReelBrief$" -TimeoutSec 6
        Assert-True ($null -ne $panel0b) "Second-instance launch revealed main panel"

        Stop-ReelBrief
        Start-Sleep -Seconds 2
        Assert-True ((Get-ReelBriefProcesses).Count -eq 0) "Zero reelbrief-desktop processes left after quit"
    }

    # ---- Rounds 1-4: Destructive fresh install / uninstall / PromptRequired checks on throwaway PermTest package ----
    if ($PermTestMsix) {
        $permPkgName = "${PackageName}PermTest"
        Step "=== Round 1: Throwaway fresh install ($permPkgName) & true PromptRequired check ==="
        Get-AppxPackage -Name $permPkgName -ErrorAction SilentlyContinue | Remove-AppxPackage
        Add-AppxPackage -Path $PermTestMsix
        try {
            $permPkg = Get-AppxPackage -Name $permPkgName -ErrorAction Stop
            Assert-True ($permPkg.Version -eq $ExpectedVersion) "PermTest fresh install version is $ExpectedVersion"

            # Query mic probe BEFORE launching app or calling WASAPI so Windows has never been asked for this Package Family Name.
            $permProbe = Run-MicProbe -PkgName $permPkgName
            Assert-True ($null -ne $permProbe) "PermTest MSIX --mic-probe produced JSON"
            if ($permProbe) {
                Step "PermTest MSIX mic-probe: $($permProbe | ConvertTo-Json -Compress)"
                Assert-True ($permProbe.packaged -eq $true) "PermTest mic-probe ran inside its own Package Family Name"
                Assert-True ($permProbe.appCapability -eq "UserPromptRequired" -or [string]::IsNullOrEmpty($permProbe.consentStore.app)) "Fresh PFN genuinely has no pre-granted mic consent (appCapability=$($permProbe.appCapability), consent='$($permProbe.consentStore.app)')"
            }

            Step "=== Round 2: Fresh bundled MSIX opens Main Panel (never trapped in Setup) ==="
            Launch-PackagedApp -PkgName $permPkgName
            $permPanel = Wait-ForWindowTitle -TitleRegex "^ReelBrief$" -TimeoutSec 12
            Assert-True ($null -ne $permPanel) "Fresh bundled MSIX opened Main Panel directly"
            $permSetup = Wait-ForWindowTitle -TitleRegex "Welcome to ReelBrief" -TimeoutSec 2
            Assert-True ($null -eq $permSetup) "Fresh bundled MSIX did NOT block in Setup (all tools bundled)"
            if ($permPanel) {
                $hwndP = [IntPtr]$permPanel.Current.NativeWindowHandle
                Bring-WindowToTop $hwndP
                Save-Screenshot "round2-permtest-fresh-panel" $hwndP | Out-Null
                Release-WindowTop $hwndP
            }

            Step "=== Round 3: Close Main Panel & Quit cleanly ==="
            Stop-ReelBrief
            Start-Sleep -Seconds 2
            Assert-True ((Get-ReelBriefProcesses).Count -eq 0) "Zero stray processes after quitting PermTest"

            Step "=== Round 4: Repeat cold relaunch & verify still no Setup loop ==="
            Launch-PackagedApp -PkgName $permPkgName
            $permPanel2 = Wait-ForWindowTitle -TitleRegex "^ReelBrief$" -TimeoutSec 10
            Assert-True ($null -ne $permPanel2) "PermTest cold relaunch opened Main Panel"
            $permSetup2 = Wait-ForWindowTitle -TitleRegex "Welcome to ReelBrief" -TimeoutSec 2
            Assert-True ($null -eq $permSetup2) "PermTest cold relaunch did NOT open Setup"
            Stop-ReelBrief
            Start-Sleep -Seconds 2
            Assert-True ((Get-ReelBriefProcesses).Count -eq 0) "Zero stray processes after Round 4 quit"
        } finally {
            Get-Process -Name "reelbrief-desktop" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 500
            Get-AppxPackage -Name $permPkgName -ErrorAction SilentlyContinue | Remove-AppxPackage
            Step "Cleanly uninstalled throwaway $permPkgName package."
        }
    } else {
        Step "Skipping throwaway PermTest rounds (pass -PermTestMsix to enable)."
    }
}
finally {
    Stop-ReelBrief
    Restore-Prefs
    $Log | Set-Content -LiteralPath (Join-Path $OutDir "e2e.log") -Encoding UTF8
}

Write-Host ""
Write-Host "E2E log saved to: $(Join-Path $OutDir 'e2e.log')"
if ($Failures.Count -gt 0) {
    Write-Host "E2E completed with $($Failures.Count) failure(s):" -ForegroundColor Red
    $Failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}
Write-Host "E2E PASSED: all checks succeeded." -ForegroundColor Green
exit 0
