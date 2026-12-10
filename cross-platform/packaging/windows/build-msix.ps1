<#
.SYNOPSIS
    Build and package ReelBrief as a Windows MSIX: for Microsoft Partner Center (-Store) or for a local
    sideload install (-SignPfx, optionally -Install).

.DESCRIPTION
    The package root holds the tray app (reelbrief-desktop.exe with its Qt DLLs, from -DesktopStage), the notes tool
    (reelbrief-cli.exe, built here) and the bundled speech tools (tools\, models\, licenses\, from -ToolsDir). The CLI
    looks for tools\ and models\ next to itself. Produce the inputs first:
        cross-platform\packaging\windows\fetch-tools.ps1                 -> cross-platform\target\bundled-tools
        cross-platform\desktop\tools\stage-windows.ps1 -BuildDir build -OutDir stage

    Store upload:   -Store. AppxManifest.xml holds the identity Partner Center reserved for ReelBrief (Product management >
                    Product identity); -IdentityName, -Publisher, -PublisherDisplayName override it. Unsigned: the Store signs the package.
    Local sideload: make-dev-cert.ps1 once, then -SignPfx <dev.pfx>. Publisher defaults to the certificate's subject
                    ("CN=ReelBrief Dev" for make-dev-cert.ps1); it must equal the manifest's Publisher exactly or
                    Windows refuses to install. -Install then installs it for you.

.EXAMPLE
    # Store build
    .\build-msix.ps1 -DesktopStage ..\desktop\stage -ToolsDir ..\target\bundled-tools -Version 1.0.0.0 -Store

.EXAMPLE
    # Local test install
    .\build-msix.ps1 -DesktopStage ..\desktop\stage -ToolsDir ..\target\bundled-tools `
        -SignPfx ..\target\dev-cert\dev.pfx -SignPassword reelbrief-dev -Install
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$DesktopStage,
    # Folder produced by fetch-tools.ps1 (tools\, models\, licenses\).
    [Parameter(Mandatory = $true)]
    [string]$ToolsDir,
    [ValidatePattern('^\d+\.\d+\.\d+\.\d+$')]
    [string]$Version = "1.1.0.0",
    # Package/Identity/Publisher: the Partner Center value for the Store, or the signing certificate's subject.
    [string]$Publisher = "",
    # Package/Properties/PublisherDisplayName from Partner Center.
    [string]$PublisherDisplayName = "",
    # Package/Identity/Name from Partner Center.
    [string]$IdentityName = "",
    # Local testing only: appended to the identity name (ReelBrief becomes NemanjaG.ReelBrief<suffix>), so the package
    # gets a family name of its own, Windows holds no microphone decision for it yet, and it installs beside the real
    # one without replacing it. Letters and digits only. Refused with -Store.
    [ValidatePattern('^[A-Za-z0-9]{0,16}$')]
    [string]$IdentitySuffix = "",
    # Store upload: the identity must be the real Partner Center one, never a placeholder or the dev certificate.
    [switch]$Store,
    # Sign with this .pfx (local sideload testing; leave unsigned for the Store).
    [string]$SignPfx = "",
    [string]$SignPassword = "",
    # After packing a signed build, replace any installed ReelBrief with it.
    [switch]$Install,
    [string]$Arch = "x64",
    [string]$OutputDir = "dist"
)

$ErrorActionPreference = "Stop"

$DevPublisher = "CN=ReelBrief Dev"

if (-not (Test-Path (Join-Path $DesktopStage "reelbrief-desktop.exe"))) {
    throw "-DesktopStage '$DesktopStage' has no reelbrief-desktop.exe; run desktop\tools\stage-windows.ps1 first"
}
$DesktopStage = (Resolve-Path $DesktopStage).Path
foreach ($need in "tools\ffmpeg.exe", "tools\ffprobe.exe", "tools\whisper-cli.exe", "models\ggml-base.en.bin", "models\ggml-silero-v5.1.2.bin") {
    if (-not (Test-Path (Join-Path $ToolsDir $need))) {
        throw "-ToolsDir '$ToolsDir' is missing $need; run packaging\windows\fetch-tools.ps1 and pass its output folder"
    }
}
$ToolsDir = (Resolve-Path $ToolsDir).Path
if ($SignPfx) {
    if (-not (Test-Path $SignPfx)) { throw "-SignPfx '$SignPfx' not found; run packaging\windows\make-dev-cert.ps1" }
    $SignPfx = (Resolve-Path $SignPfx).Path
}
if ($Install -and -not $SignPfx) { throw "-Install needs a signed package: pass -SignPfx (see make-dev-cert.ps1)" }

# The publisher a sideloaded package must carry is the certificate's subject, character for character.
if ($SignPfx) {
    try {
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($SignPfx, $SignPassword)
    } catch {
        throw "Could not open $SignPfx (wrong -SignPassword?): $($_.Exception.Message)"
    }
    $certSubject = $cert.Subject
    $cert.Dispose()
    if ([string]::IsNullOrWhiteSpace($Publisher)) {
        $Publisher = $certSubject
    } elseif ($Publisher -ne $certSubject) {
        throw "-Publisher '$Publisher' differs from the certificate subject '$certSubject'; Windows would refuse to install the package"
    }
}
if ($Store -and $SignPfx) { throw "-Store builds are unsigned (the Store signs them): drop -SignPfx" }
if ($Store -and $IdentitySuffix) { throw "-IdentitySuffix is for throwaway test packages: a Store build keeps the identity Partner Center reserved" }

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$WorkspaceDir = Resolve-Path (Join-Path $ScriptDir "..\..")
$StageDir = Join-Path $WorkspaceDir "target\msix-stage"
$AssetsDir = Join-Path $StageDir "Assets"
$OutPath = Join-Path $WorkspaceDir $OutputDir

# Windows SDK tools: PATH first (Developer Command Prompt), else the newest installed SDK.
function Find-SdkTool([string]$Name) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($root in "${env:ProgramFiles(x86)}\Windows Kits\10\bin", "${env:ProgramFiles}\Windows Kits\10\bin") {
        if (-not (Test-Path $root)) { continue }
        $found = Get-ChildItem -Path (Join-Path $root "*\x64\$Name") -ErrorAction SilentlyContinue |
            Sort-Object { try { [version]$_.Directory.Parent.Name } catch { [version]"0.0" } } -Descending |
            Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}
$MakeAppx = Find-SdkTool "makeappx.exe"
if (-not $MakeAppx) { throw "makeappx.exe not found: install the Windows 10/11 SDK (the 'Windows SDK for Desktop C++ apps' component)" }
$SdkBin = Split-Path -Parent $MakeAppx
$MakePri = Join-Path $SdkBin "makepri.exe"
if (-not (Test-Path $MakePri)) { $MakePri = Find-SdkTool "makepri.exe" }
if (-not $MakePri) { throw "makepri.exe not found next to ${MakeAppx}: reinstall the Windows SDK" }
$SignTool = $null
if ($SignPfx) {
    $SignTool = Join-Path $SdkBin "signtool.exe"
    if (-not (Test-Path $SignTool)) { $SignTool = Find-SdkTool "signtool.exe" }
    if (-not $SignTool) { throw "signtool.exe not found next to ${MakeAppx}: reinstall the Windows SDK" }
}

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
# ... the notes tool next to it ...
Copy-Item $BinaryPath (Join-Path $StageDir "reelbrief-cli.exe")
# ... and the speech tools, models and their licence texts (named folders: the stamp file in -ToolsDir stays out).
foreach ($sub in "tools", "models", "licenses") {
    Copy-Item -Path (Join-Path $ToolsDir $sub) -Destination $StageDir -Recurse -Force
}
# whisper-cli.exe runs from tools\, where Windows does not look in the package root for the C++ runtime: give it its own.
$CrtDlls = @(Get-ChildItem -Path $StageDir -File | Where-Object { $_.Name -match '^(vcruntime140(_1)?|msvcp140.*|concrt140)\.dll$' })
if ($CrtDlls.Count -eq 0) {
    throw "No Visual C++ runtime DLLs in -DesktopStage: re-run desktop\tools\stage-windows.ps1 (it copies them from the Visual Studio redistributable folder)"
}
foreach ($dll in $CrtDlls) { Copy-Item $dll.FullName (Join-Path $StageDir "tools") -Force }

# Tile and logo images in every scale and target size (make-assets.ps1 generates them from Resources\AppIcon.png).
Copy-Item -Path (Join-Path $ScriptDir "Assets\*.png") -Destination $AssetsDir -Force
foreach ($base in "StoreLogo.png", "Square44x44Logo.png", "Square150x150Logo.png", "Wide310x150Logo.png") {
    if (-not (Test-Path (Join-Path $AssetsDir $base))) { throw "Assets\$base is missing; run packaging\windows\make-assets.ps1" }
}
# The Store rejects any image of 204800 bytes or more (WACK "App resources"); make-assets.ps1 leaves such scales out.
foreach ($png in Get-ChildItem -Path $AssetsDir -File) {
    if ($png.Length -ge 204800) { throw "Assets\$($png.Name) is $($png.Length) bytes; the Store limit is under 204800. Re-run packaging\windows\make-assets.ps1 (it skips oversized scales) or shrink the file" }
}

# Stamp the identity into the staged AppxManifest.xml through the XML tree, so only the Identity attributes change.
$ManifestSrc = Join-Path $ScriptDir "AppxManifest.xml"
$ManifestDst = Join-Path $StageDir "AppxManifest.xml"
$ManifestDoc = New-Object System.Xml.XmlDocument
$ManifestDoc.PreserveWhitespace = $true
$ManifestDoc.Load($ManifestSrc)
$ns = New-Object System.Xml.XmlNamespaceManager($ManifestDoc.NameTable)
$ns.AddNamespace("m", "http://schemas.microsoft.com/appx/manifest/foundation/windows10")
$identity = $ManifestDoc.SelectSingleNode("/m:Package/m:Identity", $ns)
$displayName = $ManifestDoc.SelectSingleNode("/m:Package/m:Properties/m:PublisherDisplayName", $ns)
$identity.SetAttribute("Version", $Version)
$identity.SetAttribute("ProcessorArchitecture", $Arch)
if (-not [string]::IsNullOrWhiteSpace($IdentityName)) { $identity.SetAttribute("Name", $IdentityName) }
if ($IdentitySuffix) {
    $identity.SetAttribute("Name", $identity.GetAttribute("Name") + $IdentitySuffix)
    # The `reelbrief-cli` console alias belongs to the real install: a test package must not take it over (or take it away when removed).
    foreach ($node in @($ManifestDoc.SelectNodes("//*[local-name()='Application']/*[local-name()='Extensions']"))) { [void]$node.ParentNode.RemoveChild($node) }
}
if (-not [string]::IsNullOrWhiteSpace($Publisher)) { $identity.SetAttribute("Publisher", $Publisher) }
if (-not [string]::IsNullOrWhiteSpace($PublisherDisplayName)) { $displayName.InnerText = $PublisherDisplayName }
if ($Store) {
    foreach ($value in $identity.GetAttribute("Name"), $identity.GetAttribute("Publisher"), $displayName.InnerText) {
        if ($value -match 'REPLACE_WITH' -or [string]::IsNullOrWhiteSpace($value)) { throw "-Store: the package identity is incomplete ('$value'); use the values Partner Center shows under Product management > Product identity" }
    }
    if ($identity.GetAttribute("Publisher") -eq $DevPublisher) { throw "-Store cannot use the development publisher $DevPublisher" }
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
$writer = New-Object System.IO.StreamWriter($ManifestDst, $false, $utf8)
try { $ManifestDoc.Save($writer) } finally { $writer.Dispose() }
$FinalName = $identity.GetAttribute("Name")
$FinalPublisher = $identity.GetAttribute("Publisher")
Write-Host "    Identity $FinalName / $FinalPublisher / $Version ($Arch)"

# resources.pri maps Assets\Square44x44Logo.png to the .scale-NNN / .targetsize-NN files. Index only the assets: the
# package root holds hundreds of megabytes of models that makepri has no business reading.
$PriDir = Join-Path $WorkspaceDir "target\msix-pri"
if (Test-Path $PriDir) { Remove-Item -Recurse -Force $PriDir }
New-Item -ItemType Directory -Force -Path (Join-Path $PriDir "Assets") | Out-Null
Copy-Item -Path (Join-Path $AssetsDir "*.png") -Destination (Join-Path $PriDir "Assets") -Force
Copy-Item $ManifestDst (Join-Path $PriDir "AppxManifest.xml")
$PriConfig = Join-Path $WorkspaceDir "target\msix-priconfig.xml"   # outside the indexed folder
Write-Host "==> Generating resources.pri via $MakePri..."
& $MakePri createconfig /cf $PriConfig /dq en-US /pv 10.0.0 /o | Out-Null
if ($LASTEXITCODE -ne 0) { throw "makepri createconfig failed with exit code $LASTEXITCODE" }
# One package, one resources.pri: drop the section that splits resources into per-language / per-scale packages.
$priDoc = New-Object System.Xml.XmlDocument
$priDoc.Load($PriConfig)
foreach ($node in @($priDoc.SelectNodes("/resources/packaging"))) { [void]$node.ParentNode.RemoveChild($node) }
$priDoc.Save($PriConfig)
& $MakePri new /pr $PriDir /cf $PriConfig /mn (Join-Path $PriDir "AppxManifest.xml") /of (Join-Path $StageDir "resources.pri") /o | Out-Null
if ($LASTEXITCODE -ne 0) { throw "makepri new failed with exit code $LASTEXITCODE" }

$MsixFile = Join-Path $OutPath "ReelBrief$IdentitySuffix-$Version-$Arch.msix"
Write-Host "==> Packing MSIX via $MakeAppx..."
& $MakeAppx pack /d $StageDir /p $MsixFile /o
if ($LASTEXITCODE -ne 0) { throw "makeappx.exe failed with exit code $LASTEXITCODE" }

if ($SignPfx) {
    Write-Host "==> Signing with $SignPfx..."
    $signArgs = @("sign", "/fd", "SHA256", "/a", "/f", $SignPfx)
    if ($SignPassword) { $signArgs += @("/p", $SignPassword) }
    & $SignTool @signArgs $MsixFile
    if ($LASTEXITCODE -ne 0) { throw "signtool.exe failed with exit code $LASTEXITCODE" }
}

Write-Host "==> Created $MsixFile"
Write-Host "    SHA-256 $((Get-FileHash -Algorithm SHA256 -LiteralPath $MsixFile).Hash.ToLowerInvariant())"

if ($Install) {
    Write-Host "==> Installing (replacing any installed $FinalName)..."
    # A same-version reinstall is refused, and a package from another publisher cannot be updated in place.
    Get-AppxPackage -Name $FinalName | Remove-AppxPackage
    Add-AppxPackage -Path $MsixFile
    Write-Host "    Installed. Start it from the Start menu (ReelBrief), or run: reelbrief-cli --help"
}
