# OBS Virtual Mic: read-only host readiness diagnostic (Windows 10/11).
# Does NOT install a driver, change boot configuration, or change security settings.
[CmdletBinding()]
param([string]$DriverFolder = "")

$ErrorActionPreference = 'Stop'
Write-Host ""
Write-Host "=== OBS Virtual Mic - Windows Readiness (READ ONLY) ===" -ForegroundColor Cyan
$notes = New-Object System.Collections.Generic.List[string]
$endpointFound = $false
$packageChecked = $false
$packageSigned = $false

try {
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [int]$os.CurrentBuildNumber
    # ProductName may still say Windows 10 on Windows 11 installations.
    $family = if ($build -ge 22000) { 'Windows 11' } else { 'Windows 10' }
    $editionSuffix = if ($os.EditionID -eq 'Professional' -or
                         $os.ProductName -match ' Pro') { ' Pro' } else { '' }
    $release = if ($os.DisplayVersion) { " version $($os.DisplayVersion)" } else { '' }
    Write-Host ("Windows: {0}{1}{2}; build {3}; architecture {4}" -f
        $family, $editionSuffix, $release, $build, $env:PROCESSOR_ARCHITECTURE)
    if ($build -lt 16299) { $notes.Add("Unsupported OS build: requires Windows 10 1709 or newer.") }
} catch {
    $notes.Add("Could not read Windows build: $($_.Exception.Message)")
}
try {
    $sb = Confirm-SecureBootUEFI -ErrorAction Stop
    Write-Host ("Secure Boot enabled: {0}" -f $sb)
} catch {
    Write-Host "Secure Boot: could not determine without firmware support or extra privileges."
}
try {
    $hvci = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' -ErrorAction Stop
    Write-Host ("Memory Integrity (HVCI) configured enabled: {0}" -f ([int]$hvci.Enabled -eq 1))
} catch {
    Write-Host "Memory Integrity (HVCI): unknown or not configured."
}

$obsCandidates = @(
    "$env:ProgramFiles\obs-studio\obs-plugins\64bit\obs-virtual-mic.dll",
    "$env:ProgramFiles\obs-studio\obs-plugins\64bit\obs-virtual-mic\obs-virtual-mic.dll",
    "$env:APPDATA\obs-studio\plugins\obs-virtual-mic\bin\64bit\obs-virtual-mic.dll"
)
$plugin = $obsCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if ($plugin) {
    Write-Host "OBS Virtual Mic plugin DLL: present"
    Write-Host "  $plugin"
} else {
    Write-Host "OBS Virtual Mic plugin DLL: not found in standard paths (portable OBS can differ)."
}

try {
    $devices = @(Get-PnpDevice -Class AudioEndpoint -ErrorAction Stop | Where-Object { $_.FriendlyName -match 'OBS Virtual Mic' })
    if ($devices.Count) {
        $endpointFound = $true
        foreach ($d in $devices) { Write-Host ("Windows audio endpoint: {0} [{1}]" -f $d.FriendlyName, $d.Status) }
    } else {
        Write-Host "Windows audio endpoint: not present (expected before installing a signed driver)."
    }
} catch {
    Write-Host "Windows audio endpoint: could not query device list."
}

if ($DriverFolder) {
    $folder = Resolve-Path -LiteralPath $DriverFolder -ErrorAction SilentlyContinue
    if (-not $folder) {
        $notes.Add("Driver folder not found: $DriverFolder")
    } else {
        $packageChecked = $true
        foreach ($name in @('obs-virtual-mic.sys', 'obs-virtual-mic.inf', 'obs-virtual-mic.cat')) {
            $file = Join-Path $folder.Path $name
            if (Test-Path -LiteralPath $file) {
                $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
                Write-Host ("{0}: present; SHA256={1}" -f $name, $hash)
                if ($name -eq 'obs-virtual-mic.cat') {
                    try {
                        $signature = Get-AuthenticodeSignature -LiteralPath $file -ErrorAction Stop
                        Write-Host ("  Catalog signature status: {0}" -f $signature.Status)
                        $signerName = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '(none)' }
                        Write-Host "  Catalog signer: $signerName"
                        if ($signature.Status -ne 'Valid' -or $signerName -notmatch 'Microsoft Windows Hardware Compatibility Publisher') {
                            $notes.Add("Driver catalog is not verified as Microsoft hardware-signed. DO NOT INSTALL.")
                        } else {
                            $packageSigned = $true
                        }
                    } catch {
                        $notes.Add("Could not verify driver catalog signature. DO NOT INSTALL.")
                    }
                }
            } else {
                $notes.Add("Package missing file: $name")
            }
        }
    }
} else {
    Write-Host "Driver package: not checked (optional -DriverFolder parameter omitted)."
}

Write-Host ""
if ($notes.Count) {
    Write-Host "Findings:" -ForegroundColor Yellow
    $notes | ForEach-Object { Write-Host " - $_" }
} else {
    Write-Host "No additional diagnostic warnings."
}
Write-Host ""
if (-not $endpointFound) {
    Write-Host "STATUS: Windows has NO OBS Virtual Mic recording endpoint." -ForegroundColor Yellow
}
if (-not $packageChecked) {
    Write-Host "STATUS: Driver package and Microsoft signature have NOT been checked." -ForegroundColor Yellow
} elseif (-not $packageSigned) {
    Write-Host "STATUS: A Microsoft-signed catalog has NOT been verified." -ForegroundColor Yellow
} else {
    Write-Host "STATUS: Microsoft-signed catalog appears valid; this does NOT establish HVCI compatibility or operational safety."
}
Write-Host "INSTALLATION STATUS: NOT APPROVED BY THIS SCRIPT. The experimental kernel driver requires independent testing and a valid trusted release signature." -ForegroundColor Yellow
Write-Host "IMPORTANT: Passing these checks is NOT driver safety validation, signing approval, or permission to install." -ForegroundColor Yellow
Write-Host "Never disable Secure Boot, HVCI or driver-signature enforcement to run this experiment."
Write-Host "=== END ==="
