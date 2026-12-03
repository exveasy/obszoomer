# Prepare a self-signed OBS Virtual Mic test package on the developer's physical PC.
# DOES NOT trust certificates, install/load drivers, set TESTSIGNING, disable
# Secure Boot/HVCI, modify BCD, or touch an existing Windows audio endpoint.
#
# Important ordering: (1) embed-sign SYS, (2) regenerate CAT with Inf2Cat
# using the modified SYS, (3) sign CAT. Signing SYS after CAT creation invalidates
# catalog hashes, so merely signing the original CI-generated CAT is insufficient
# for a kernel binary test-signing workflow with HVCI.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [string]$DriverFolder,
    [string]$OutputFolder = "$env:USERPROFILE\Documents\OBS-VirtualMic-HostTest-Prepared",
    [string]$Thumbprint = 'D7B9F6173670B6B8FAD97D371FDAFAA6165AFE4F'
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
$inf2cat = Find-WdkTool -Name 'Inf2Cat.exe'
if (-not $signTool -or -not $inf2cat) {
    Write-Host "SignTool: $signTool"
    Write-Host "Inf2Cat: $inf2cat"
    throw 'Windows SDK/WDK SignTool and Inf2Cat are both required. Install official Microsoft WDK/SDK tools before continuing.'
}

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
# DO NOT copy old catalog: it was generated for the original unsigned SYS.
$sys = Join-Path $output 'obs-virtual-mic.sys'
Write-Host "1/3 Embed-signing a COPY of the kernel .sys ..."
& $signTool sign /v /s My /sha1 $Thumbprint /fd SHA256 $sys
if ($LASTEXITCODE -ne 0) { throw "SignTool SYS signing failed (exit $LASTEXITCODE)" }

Write-Host "2/3 Regenerating catalog for the newly signed SYS ..."
& $inf2cat "/driver:$output" '/os:10_GE_X64' /verbose
if ($LASTEXITCODE -ne 0) { throw "Inf2Cat failed (exit $LASTEXITCODE); do not reuse old .cat" }
$cat = Join-Path $output 'obs-virtual-mic.cat'
if (-not (Test-Path -LiteralPath $cat -PathType Leaf)) {
    throw 'Inf2Cat did not create obs-virtual-mic.cat.'
}

Write-Host "3/3 Test-signing regenerated catalog ..."
& $signTool sign /v /s My /sha1 $Thumbprint /fd SHA256 $cat
if ($LASTEXITCODE -ne 0) { throw "SignTool CAT signing failed (exit $LASTEXITCODE)" }
$sysSig = Get-AuthenticodeSignature -LiteralPath $sys
$catSig = Get-AuthenticodeSignature -LiteralPath $cat
if (-not $sysSig.SignerCertificate -or $sysSig.SignerCertificate.Thumbprint -ne $Thumbprint) {
    throw 'Embedded SYS signature is missing or does not match local certificate.'
}
if (-not $catSig.SignerCertificate -or $catSig.SignerCertificate.Thumbprint -ne $Thumbprint) {
    throw 'CAT signature is missing or does not match local certificate.'
}
Write-Host ""
Write-Host "Prepared a SELF-SIGNED test package: $output" -ForegroundColor Green
Write-Host "SYS signer: $($sysSig.SignerCertificate.Subject); trust status: $($sysSig.Status)"
Write-Host "CAT signer: $($catSig.SignerCertificate.Subject); trust status: $($catSig.Status)"
Write-Host "UnknownError/NotTrusted is expected until the test certificate is trusted on a dedicated test OS."
Write-Host "SYS SHA256: $((Get-FileHash -LiteralPath $sys -Algorithm SHA256).Hash)"
Write-Host "CAT SHA256: $((Get-FileHash -LiteralPath $cat -Algorithm SHA256).Hash)"
Write-Warning 'This is NOT a Microsoft hardware-signed driver and is NOT ready for ordinary Windows 11 installation.'
Write-Warning 'The script did NOT install a driver or change your Windows security/boot configuration.'
Write-Host "=== END ==="
