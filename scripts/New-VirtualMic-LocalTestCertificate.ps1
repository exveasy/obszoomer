# Creates a free, LOCAL self-signed code-signing certificate for OBS Virtual Mic.
# Optionally signs a COPY of the unsigned driver's .cat with SignTool.
# NEVER installs any kernel driver, trusts the certificate as a root, changes
# Secure Boot/HVCI/TESTSIGNING, or modifies the input driver files.
# A self-signed certificate is NOT a Microsoft hardware release signature.
[CmdletBinding()]
param(
    [string]$DriverFolder = "",
    [string]$OutputFolder = "$env:USERPROFILE\Documents\OBS-VirtualMic-Local-Test",
    [switch]$NewCertificate
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Write-Host "=== OBS Virtual Mic - LOCAL TEST CERTIFICATE (NO INSTALL) ===" -ForegroundColor Cyan

$subject = 'CN=OBS Virtual Mic Local Test Only'
$store = 'Cert:\CurrentUser\My'
$existing = @(Get-ChildItem -Path $store -CodeSigningCert -ErrorAction Stop |
    Where-Object { $_.Subject -eq $subject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(30) } |
    Sort-Object NotAfter -Descending)
if ($existing.Count -gt 0 -and -not $NewCertificate) {
    $cert = $existing[0]
    Write-Host "Reusing an existing local code-signing certificate."
} else {
    $certOptions = @{
        Type = 'CodeSigningCert'
        Subject = $subject
        FriendlyName = 'OBS Virtual Mic Local Test Only (NOT FOR RELEASE)'
        CertStoreLocation = $store
        KeyAlgorithm = 'RSA'
        KeyLength = 3072
        HashAlgorithm = 'SHA256'
        KeyExportPolicy = 'NonExportable'
        NotAfter = (Get-Date).AddYears(1)
    }
    $cert = New-SelfSignedCertificate @certOptions
    Write-Host "Created a new local self-signed code-signing certificate."
}
Write-Host "Subject:    $($cert.Subject)"
Write-Host "Thumbprint: $($cert.Thumbprint)"
Write-Host "Expires:    $($cert.NotAfter)"
Write-Host "Private key: kept in CurrentUser\My; not exported."
Write-Host "Trusted root store: NOT CHANGED."
Write-Host "Secure Boot / Memory Integrity / BCD settings: NOT CHANGED."

if (-not $DriverFolder) {
    Write-Host ""
    Write-Host "Certificate creation complete. To sign a COPY of a test driver catalog,"
    Write-Host "run this script again with -DriverFolder pointing to an EXTRACTED unsigned driver package."
    Write-Host "This does not make the driver installable on normal protected Windows." -ForegroundColor Yellow
    Write-Host "=== END ==="
    return
}

$source = (Resolve-Path -LiteralPath $DriverFolder -ErrorAction Stop).Path
$required = @('obs-virtual-mic.cat','obs-virtual-mic.inf','obs-virtual-mic.sys')
foreach ($name in $required) {
    if (-not (Test-Path -LiteralPath (Join-Path $source $name) -PathType Leaf)) {
        throw "Missing $name in driver folder $source"
    }
}

$kits = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Windows Kits\10\bin'
$signTool = $null
if (Test-Path -LiteralPath $kits) {
    $signTool = Get-ChildItem -LiteralPath $kits -Filter signtool.exe -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '[\\/]x64[\\/]' } |
        Sort-Object FullName -Descending |
        Select-Object -First 1
}
if (-not $signTool) {
    Write-Warning "SignTool.exe (Windows SDK) was not found. Certificate has been created; catalog NOT signed."
    Write-Host "Install the Microsoft Windows SDK signing tools if you want to test-sign a copied .cat."
    Write-Host "=== END ==="
    return
}

$target = [System.IO.Path]::GetFullPath($OutputFolder)
if ($target.TrimEnd('\') -ieq $source.TrimEnd('\')) {
    throw 'OutputFolder must differ from DriverFolder; original inputs are NEVER overwritten.'
}
New-Item -ItemType Directory -Force -Path $target | Out-Null
$existingFiles = @(Get-ChildItem -LiteralPath $target -Force)
if ($existingFiles.Count -gt 0) {
    throw "OutputFolder is not empty: $target. Supply a NEW empty folder to avoid overwriting."
}
foreach ($name in $required) {
    Copy-Item -LiteralPath (Join-Path $source $name) -Destination (Join-Path $target $name)
}
$pdb = Join-Path $source 'obs-virtual-mic.pdb'
if (Test-Path -LiteralPath $pdb) {
    Copy-Item -LiteralPath $pdb -Destination (Join-Path $target 'obs-virtual-mic.pdb')
}

$cat = Join-Path $target 'obs-virtual-mic.cat'
Write-Host "Signing a COPY of $cat (no installer or driver loading)."
& $signTool.FullName sign /v /s My /sha1 $cert.Thumbprint /fd SHA256 $cat
if ($LASTEXITCODE -ne 0) {
    throw "SignTool failed (exit code $LASTEXITCODE). Certificate was created, but catalog signature is not complete."
}
Write-Host "Local test-signature written to COPY: $cat" -ForegroundColor Green
Write-Host "SignTool hash: $((Get-FileHash -LiteralPath $cat -Algorithm SHA256).Hash)"
Write-Host ""
Write-Host "IMPORTANT: Self-signed != Microsoft hardware-signed." -ForegroundColor Yellow
Write-Host "DO NOT install this experimental driver on your everyday PC." -ForegroundColor Yellow
Write-Host "Do NOT disable Secure Boot, HVCI or driver signature enforcement." -ForegroundColor Yellow
Write-Host "=== END ==="
