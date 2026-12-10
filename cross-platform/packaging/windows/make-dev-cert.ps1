<#
.SYNOPSIS
    Create (once) the self-signed code-signing certificate for local sideload tests of the ReelBrief MSIX.

.DESCRIPTION
    Creates "CN=ReelBrief Dev" in Cert:\CurrentUser\My (reused on later runs) and exports it next to the build output:
        dev.pfx   private key, what build-msix.ps1 -SignPfx signs with
        dev.cer   public part, what Windows must trust before it installs a package signed with it
    The folder (default cross-platform\target\dev-cert) is not tracked by git. The key only ever signs test builds of
    this app on this computer; the .pfx password is not a secret.

    Windows installs a sideloaded package only when its certificate is in LocalMachine\TrustedPeople, which needs an
    elevated shell. Either run the command this script prints in an administrator PowerShell, or pass -Trust and
    accept the UAC prompt. Never share dev.cer for other computers: trusting it lets its owner install packages.
    Remove the trust again with -Untrust.

.EXAMPLE
    .\make-dev-cert.ps1 -Trust
#>
[CmdletBinding()]
param(
    [string]$OutDir = "",
    [string]$Password = "reelbrief-dev",
    # Add the certificate to LocalMachine\TrustedPeople through an elevated PowerShell (shows a UAC prompt).
    [switch]$Trust,
    # Remove the certificate from LocalMachine\TrustedPeople (elevated), then stop.
    [switch]$Untrust
)

$ErrorActionPreference = "Stop"

$Subject = "CN=ReelBrief Dev"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = Join-Path $ScriptDir "..\..\target\dev-cert" }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path
$PfxPath = Join-Path $OutDir "dev.pfx"
$CerPath = Join-Path $OutDir "dev.cer"

function Test-Trusted([string]$Thumbprint) {
    Test-Path "Cert:\LocalMachine\TrustedPeople\$Thumbprint"
}

# Run a command in an elevated Windows PowerShell and wait; throws when the user declines or it fails.
function Invoke-Elevated([string]$Command) {
    # A failing cmdlet only prints in a fresh shell; make it set the exit code.
    $Command = "`$ErrorActionPreference = 'Stop'; $Command"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    try {
        $p = Start-Process -FilePath "powershell.exe" -Verb RunAs -Wait -PassThru -WindowStyle Hidden `
            -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encoded
    } catch {
        throw "The elevated PowerShell did not start (UAC prompt declined?): $($_.Exception.Message)"
    }
    if ($p.ExitCode -ne 0) { throw "The elevated command failed with exit code $($p.ExitCode)" }
}

if ($Untrust) {
    $existing = Get-ChildItem Cert:\LocalMachine\TrustedPeople | Where-Object { $_.Subject -eq $Subject }
    if (-not $existing) { Write-Host "$Subject is not in LocalMachine\TrustedPeople."; return }
    $thumbs = ($existing | ForEach-Object { "'" + $_.Thumbprint + "'" }) -join ","
    Invoke-Elevated "foreach (`$t in @($thumbs)) { Remove-Item (Join-Path 'Cert:\LocalMachine\TrustedPeople' `$t) }"
    Write-Host "Removed $Subject from LocalMachine\TrustedPeople."
    return
}

# One of our certificates that still has its private key and a month of validity; make a new one when none is left.
$FriendlyName = "ReelBrief Dev (sideload testing)"
$cert = Get-ChildItem Cert:\CurrentUser\My |
    Where-Object { $_.Subject -eq $Subject -and $_.FriendlyName -eq $FriendlyName -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(30) } |
    Sort-Object NotAfter -Descending | Select-Object -First 1
if ($cert) {
    Write-Host "==> Using existing certificate $($cert.Thumbprint) (valid until $($cert.NotAfter.ToString('yyyy-MM-dd')))"
} else {
    Write-Host "==> Creating $Subject..."
    # Basic constraints CA:FALSE + Code Signing (1.3.6.1.5.5.7.3.3): what a package-signing certificate needs.
    $cert = New-SelfSignedCertificate -Type Custom -Subject $Subject -FriendlyName $FriendlyName `
        -KeyUsage DigitalSignature -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 `
        -CertStoreLocation "Cert:\CurrentUser\My" -NotAfter (Get-Date).AddYears(3) `
        -TextExtension @("2.5.29.37={text}1.3.6.1.5.5.7.3.3", "2.5.29.19={text}")
}

# Re-export unless dev.pfx already holds this certificate under this password.
$pfxIsCurrent = $false
if (Test-Path $PfxPath) {
    try {
        $existingPfx = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($PfxPath, $Password)
        $pfxIsCurrent = ($existingPfx.Thumbprint -eq $cert.Thumbprint)
        $existingPfx.Dispose()
    } catch { }
}
if (-not $pfxIsCurrent) {
    $secure = ConvertTo-SecureString -String $Password -AsPlainText -Force
    Export-PfxCertificate -Cert $cert -FilePath $PfxPath -Password $secure | Out-Null
}
Export-Certificate -Cert $cert -FilePath $CerPath -Type CERT -Force | Out-Null
Write-Host "    $PfxPath"
Write-Host "    $CerPath"

if (Test-Trusted $cert.Thumbprint) {
    Write-Host "==> Already trusted for sideloading (LocalMachine\TrustedPeople)."
} elseif ($Trust) {
    Write-Host "==> Trusting the certificate (accept the UAC prompt)..."
    Invoke-Elevated "Import-Certificate -FilePath '$CerPath' -CertStoreLocation 'Cert:\LocalMachine\TrustedPeople' | Out-Null"
    if (-not (Test-Trusted $cert.Thumbprint)) { throw "The certificate is still not in LocalMachine\TrustedPeople" }
    Write-Host "    Trusted."
} else {
    Write-Host ""
    Write-Host "Windows installs packages signed with this certificate only after it is trusted. Run this once in an"
    Write-Host "ADMINISTRATOR PowerShell (or run this script again with -Trust):"
    Write-Host ""
    Write-Host "    Import-Certificate -FilePath '$CerPath' -CertStoreLocation Cert:\LocalMachine\TrustedPeople"
    Write-Host ""
}
Write-Host "Sign a build with: build-msix.ps1 -SignPfx '$PfxPath' -SignPassword $Password -Install"
