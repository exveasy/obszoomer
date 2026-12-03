# Prepare a self-signed OBS Virtual Mic test package on the developer's physical PC.
# DOES NOT trust certificates, install/load drivers, set TESTSIGNING, disable
# Secure Boot/HVCI, modify BCD, or touch an existing Windows audio endpoint.
#
# Default: catalog-only test signing (valid signing method for a non-boot-start
# driver; the original .sys/.inf must be left UNMODIFIED after Inf2Cat).
# Optional -EmbeddedSignature mode: embed-sign SYS, regenerate CAT with Inf2Cat,
# then sign CAT. Do not mix an altered SYS with an older catalog.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [string]$DriverFolder,
    [string]$OutputFolder = "$env:USERPROFILE\Documents\OBS-VirtualMic-HostTest-Prepared",
    [string]$Thumbprint = 'D7B9F6173670B6B8FAD97D371FDAFAA6165AFE4F',
    [switch]$EmbeddedSignature
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Write-Host "=== OBS Virtual Mic - PREPARE TEST PACKAGE, NO INSTALL ===" -ForegroundColor Cyan

function Find-WdkTool {
    param([string]$Name)
    $kits = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Windows Kits\10'
    if (-not (Test-Path -LiteralPath $kits)) { return $null }
    $dirs = @((Join-Path $kits 'bin'), (Join-Path $kits 'Tools'))
    foreach ($dir in $dirs) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $candidate = Get-ChildItem -LiteralPath $dir -File -Recurse -Filter $Name -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '[\\/]x64[\\/]' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($candidate) { return $candidate.FullName }
    }
    return $null
}

# Preflight only; do not make OS/boot/security changes.
$os = Get-CimInstance Win32_OperatingSystem
Write-Host "Host OS: $($os.Caption) [build $($os.BuildNumber)]"
try {
    Write-Host "Secure Boot: $(Confirm-SecureBootUEFI -ErrorAction Stop)"
} catch {
    Write-Host "Secure Boot: status unavailable from this session"
}
try {
    $hvci = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity'
    Write-Host "HVCI configured enabled: $([int]$hvci.Enabled -eq 1)"
} catch {
    Write-Host "HVCI configured status: unavailable"
}
$systemDrive = $env:SystemDrive
if (-not $systemDrive) { $systemDrive = 'C:' }
$drive = Get-PSDrive -Name ($systemDrive.TrimEnd(':')) -ErrorAction SilentlyContinue
if ($drive) {
    $freeGB = [math]::Round($drive.Free / 1GB, 1)
    Write-Host "System drive free space: $freeGB GB"
    if ($freeGB -lt 15) {
        Write-Warning "Less than 15 GB free on system drive. Do NOT load an experimental kernel driver: ensure recovery and crash-dump capacity before any on-PC testing."
    }
}

$source = (Resolve-Path -LiteralPath $DriverFolder -ErrorAction Stop).Path
foreach ($name in @('obs-virtual-mic.sys','obs-virtual-mic.inf','obs-virtual-mic.cat')) {
    if (-not (Test-Path -LiteralPath (Join-Path $source $name) -PathType Leaf)) {
        throw "Driver source folder missing $name : $source"
    }
}
$certPath = "Cert:\CurrentUser\My\$Thumbprint"
$cert = Get-Item -LiteralPath $certPath -ErrorAction Stop
if (-not $cert.HasPrivateKey) { throw 'Code-signing certificate has no private key.' }
if ($cert.NotAfter -le (Get-Date)) { throw 'Code-signing certificate expired.' }
$signTool = Find-WdkTool -Name 'signtool.exe'
if (-not $signTool) {
    throw 'SignTool is required; install the official Microsoft Windows SDK signing tools.'
}
$inf2cat = $null
if ($EmbeddedSignature) {
    $inf2cat = Find-WdkTool -Name 'Inf2Cat.exe'
    if (-not $inf2cat) {
        throw 'EmbeddedSignature mode needs Inf2Cat (Microsoft WDK). Rerun WITHOUT -EmbeddedSignature to use catalog-only signing, which needs just SignTool.'
    }
}
Write-Host "SignTool: $signTool"
Write-Host "Signing mode: $(if ($EmbeddedSignature) { 'embedded SYS + regenerated CAT' } else { 'CATALOG ONLY - SYS remains untouched' })"

$output = [System.IO.Path]::GetFullPath($OutputFolder)
if ($output.TrimEnd('\') -ieq $source.TrimEnd('\')) {
    throw 'OutputFolder must differ from the original unsigned DriverFolder.'
}
if (Test-Path -LiteralPath $output) {
    throw "OutputFolder already exists; choose a NEW empty folder. Refusing to overwrite: $output"
}
New-Item -ItemType Directory -Force -Path $output | Out-Null
Copy-Item -LiteralPath (Join-Path $source 'obs-virtual-mic.sys') -Destination (Join-Path $output 'obs-virtual-mic.sys')
Copy-Item -LiteralPath (Join-Path $source 'obs-virtual-mic.inf') -Destination (Join-Path $output 'obs-virtual-mic.inf')
if (Test-Path -LiteralPath (Join-Path $source 'obs-virtual-mic.pdb')) {
    Copy-Item -LiteralPath (Join-Path $source 'obs-virtual-mic.pdb') -Destination (Join-Path $output 'obs-virtual-mic.pdb')
}
$sys = Join-Path $output 'obs-virtual-mic.sys'
$cat = Join-Path $output 'obs-virtual-mic.cat'
if ($EmbeddedSignature) {
    # Embedded signature changes SYS hash, requiring a newly generated catalog.
    Write-Host "1/3 Embed-signing a COPY of kernel SYS ..."
    & $signTool sign /v /s My /sha1 $Thumbprint /fd SHA256 $sys
    if ($LASTEXITCODE -ne 0) { throw "SignTool SYS signing failed (exit $LASTEXITCODE)" }
    Write-Host "2/3 Regenerating catalog for changed SYS ..."
    & $inf2cat "/driver:$output" '/os:10_GE_X64' /verbose
    if ($LASTEXITCODE -ne 0) { throw "Inf2Cat failed (exit $LASTEXITCODE)" }
    if (-not (Test-Path -LiteralPath $cat -PathType Leaf)) { throw 'Inf2Cat did not create a CAT.' }
} else {
    # For non-boot-start drivers, Microsoft supports a catalog signature.
    # Preserve the CI-produced SYS and INF bytes to keep original catalog hashes valid.
    Copy-Item -LiteralPath (Join-Path $source 'obs-virtual-mic.cat') -Destination $cat
    Write-Host "1/2 Copied original CI catalog; SYS/INF hashes left unchanged."
}
Write-Host "Signing copied catalog with local test certificate ..."
& $signTool sign /v /s My /sha1 $Thumbprint /fd SHA256 $cat
if ($LASTEXITCODE -ne 0) { throw "SignTool CAT signing failed (exit $LASTEXITCODE)" }
$catSig = Get-AuthenticodeSignature -LiteralPath $cat
if (-not $catSig.SignerCertificate -or $catSig.SignerCertificate.Thumbprint -ne $Thumbprint) {
    throw 'CAT signature missing or signed with an unexpected certificate.'
}
if ($EmbeddedSignature) {
    $sysSig = Get-AuthenticodeSignature -LiteralPath $sys
    if (-not $sysSig.SignerCertificate -or $sysSig.SignerCertificate.Thumbprint -ne $Thumbprint) {
        throw 'Expected embedded SYS signature missing.'
    }
}
Write-Host "2/2 Inspecting catalog reference to SYS and INF (verification may report untrusted root):"
foreach ($filename in @('obs-virtual-mic.sys','obs-virtual-mic.inf')) {
    Write-Host "Catalog member check: $filename"
    & $signTool verify /v /pa /c $cat (Join-Path $output $filename)
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "SignTool did not establish trusted verification for $filename (exit $LASTEXITCODE). Review its detailed diagnostic: an untrusted root is expected; a hash mismatch is NOT."
    }
}
Write-Host ""
Write-Host "Prepared a SELF-SIGNED CATALOG test package: $output" -ForegroundColor Green
Write-Host "CAT signer: $($catSig.SignerCertificate.Subject); trust status: $($catSig.Status)"
Write-Host "UnknownError/NotTrusted is expected: this machine does not trust the self-signed certificate."
Write-Host "SYS SHA256: $((Get-FileHash -LiteralPath $sys -Algorithm SHA256).Hash)"
Write-Host "CAT SHA256: $((Get-FileHash -LiteralPath $cat -Algorithm SHA256).Hash)"
Write-Warning 'This is NOT a Microsoft hardware-signed driver and is NOT ready for ordinary Windows 11 installation.'
Write-Warning 'The script did NOT install a driver or change your Windows security/boot configuration.'
Write-Host "=== END ==="
