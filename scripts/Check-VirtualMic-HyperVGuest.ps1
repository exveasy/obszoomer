# READ ONLY diagnostic for OBS Virtual Mic in an ISOLATED MICROSOFT HYPER-V GUEST.
# Does not import trust roots, install/load drivers, or change boot/security.
# Refuses to run on a physical host to avoid test-driver confusion.
[CmdletBinding()]
param([string]$DriverFolder = "")
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Write-Host "=== OBS Virtual Mic - ISOLATED HYPER-V GUEST DIAGNOSTIC ===" -ForegroundColor Cyan
$system = Get-CimInstance Win32_ComputerSystem
if ($system.Manufacturer -ne 'Microsoft Corporation' -or
    $system.Model -notmatch 'Virtual Machine') {
    throw 'REFUSED: This script runs only in a Microsoft Hyper-V guest, not on your physical Windows host.'
}
Write-Host "Hyper-V guest verified: $($system.Manufacturer) / $($system.Model)"
$os = Get-CimInstance Win32_OperatingSystem
Write-Host "Guest Windows: $($os.Caption), build $($os.BuildNumber)"
try {
    $sb = Confirm-SecureBootUEFI -ErrorAction Stop
    Write-Host "Guest Secure Boot enabled: $sb"
} catch {
    Write-Host "Guest Secure Boot: could not determine"
}
try {
    $config = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity'
    Write-Host "Guest HVCI configured enabled: $([int]$config.Enabled -eq 1)"
} catch {
    Write-Host "Guest HVCI status: unknown"
}
Write-Host "Guest BCD TESTSIGNING value (if listed):"
& bcdedit.exe /enum '{current}' | Where-Object { $_ -match 'testsigning' } | ForEach-Object { Write-Host "  $_" }

try {
    $devices = @(Get-PnpDevice -Class AudioEndpoint -ErrorAction Stop |
        Where-Object { $_.FriendlyName -match 'OBS Virtual Mic' })
    if ($devices.Count -gt 0) {
        foreach ($d in $devices) {
            Write-Host "OBS Virtual Mic endpoint: $($d.FriendlyName) [$($d.Status)]"
        }
    } else {
        Write-Host "OBS Virtual Mic recording endpoint: NOT PRESENT"
    }
} catch {
    Write-Host "Windows AudioEndpoint query failed: $($_.Exception.Message)"
}
try {
    $rootDevices = @(Get-PnpDevice -ErrorAction Stop |
        Where-Object { $_.InstanceId -like 'ROOT\OBSVIRTUALMIC*' })
    if ($rootDevices.Count) {
        foreach ($d in $rootDevices) {
            Write-Host "Root test device: $($d.FriendlyName) [$($d.Status)] $($d.InstanceId)"
        }
    } else {
        Write-Host "Root test device: NOT PRESENT"
    }
} catch {
    Write-Host "Root PnP device lookup unavailable"
}

if ($DriverFolder) {
    $dir = (Resolve-Path -LiteralPath $DriverFolder -ErrorAction Stop).Path
    foreach ($filename in @('obs-virtual-mic.cat','obs-virtual-mic.sys','obs-virtual-mic.inf')) {
        $file = Join-Path $dir $filename
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "Required test package component missing: $file"
        }
        Write-Host "$filename SHA256: $((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash)"
    }
    $signature = Get-AuthenticodeSignature -LiteralPath (Join-Path $dir 'obs-virtual-mic.cat')
    Write-Host "Catalog Authenticode status (guest trust): $($signature.Status)"
    if ($signature.SignerCertificate) {
        Write-Host "Catalog signer: $($signature.SignerCertificate.Subject)"
    }
    Write-Host "A test certificate can still be untrusted here even if signed on the host."
    Write-Host "Do not interpret signature presence as release approval."
} else {
    Write-Host "DriverFolder not supplied; no package checked."
}
Write-Host "No files, driver services, BCD configuration or trust roots were changed."
Write-Host "=== END ==="
