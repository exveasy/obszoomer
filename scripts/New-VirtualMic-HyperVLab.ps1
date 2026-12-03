# Windows 11 Pro built-in Hyper-V laboratory for experimental OBS Virtual Mic.
# Default: READ-ONLY readiness report. Create VM ONLY when -Create is supplied.
# Never installs a driver, never changes host boot, Secure Boot, HVCI or BCD.
[CmdletBinding()]
param(
    [string]$IsoPath = "",
    [string]$VmName = "OBS-VirtualMic-Lab",
    [string]$VmDirectory = "",
    [switch]$Create
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Write-Host "=== OBS Virtual Mic - Hyper-V laboratory ===" -ForegroundColor Cyan
$os = Get-CimInstance Win32_OperatingSystem
$computer = Get-CimInstance Win32_ComputerSystem
$processor = @(Get-CimInstance Win32_Processor | Select-Object -First 1)[0]
Write-Host "Host: $($os.Caption) [build $($os.BuildNumber)]"
Write-Host "RAM installed: $([math]::Round($computer.TotalPhysicalMemory / 1GB, 1)) GB"
Write-Host "Free physical RAM: $([math]::Round(($os.FreePhysicalMemory * 1KB) / 1GB, 1)) GB"
Write-Host "CPU virtualization in firmware: $($processor.VirtualizationFirmwareEnabled)"
Write-Host "CPU SLAT support: $($processor.SecondLevelAddressTranslationExtensions)"

$hyperv = Get-Command New-VM -ErrorAction SilentlyContinue
if (-not $hyperv) {
    Write-Host "Hyper-V PowerShell tools: NOT AVAILABLE" -ForegroundColor Yellow
    Write-Host "Windows 11 Pro supports Hyper-V, but it may not be enabled."
    Write-Host "Open 'Turn Windows features on or off' and enable Hyper-V when ready."
} else {
    Write-Host "Hyper-V PowerShell tools: available"
    try {
        $service = Get-Service vmms -ErrorAction Stop
        Write-Host "Hyper-V Virtual Machine Management Service: $($service.Status)"
    } catch {
        Write-Host "Hyper-V VM service status: unknown"
    }
}

if ([string]::IsNullOrWhiteSpace($VmDirectory)) {
    $VmDirectory = Join-Path $env:PUBLIC 'Documents\Hyper-V\OBS-VirtualMic-Lab'
}
$vmFullPath = [System.IO.Path]::GetFullPath($VmDirectory)
$driveRoot = [System.IO.Path]::GetPathRoot($vmFullPath)
$drive = Get-PSDrive -Name ($driveRoot.Substring(0,1)) -ErrorAction SilentlyContinue
if ($drive) {
    Write-Host "VM storage: $vmFullPath"
    Write-Host "Free disk space on $driveRoot : $([math]::Round($drive.Free / 1GB, 1)) GB"
} else {
    Write-Host "VM storage: $vmFullPath (free space unavailable)"
}
Write-Host "Recommended for lab VM: 4 GB RAM and >= 80 GB dynamically allocated virtual disk."
Write-Host "Windows 11 guest also requires a Gen 2 VM, Secure Boot and virtual TPM during setup."
Write-Host "Host Secure Boot / HVCI: never changed by this script."

if (-not $Create) {
    Write-Host ""
    Write-Host "READ-ONLY CHECK COMPLETED. No VM was created."
    Write-Host 'To create a VM: supply -Create and -IsoPath "C:\path\Windows11.iso".'
    Write-Host "Creating a VM does not install or activate Windows inside it."
    Write-Host "=== END ==="
    return
}

if (-not $hyperv) { throw 'Hyper-V tools unavailable: enable Hyper-V on the host first, then reboot.' }
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Creating a VM requires PowerShell started as Administrator.'
}
if ($os.BuildNumber -lt 22000) { throw 'This script currently targets Windows 11 hosts only.' }
if ($computer.TotalPhysicalMemory -lt 8GB) { throw 'At least 8 GB of host RAM is required for this 4 GB guest configuration.' }
if ([string]::IsNullOrWhiteSpace($IsoPath)) { throw 'Missing -IsoPath. Download a Windows 11 ISO from Microsoft.' }
$iso = (Resolve-Path -LiteralPath $IsoPath -ErrorAction Stop).Path
if (-not $iso.EndsWith('.iso', [StringComparison]::OrdinalIgnoreCase)) { throw 'IsoPath must point to a Windows 11 ISO.' }
if (Get-VM -Name $VmName -ErrorAction SilentlyContinue) { throw "VM already exists: $VmName. No changes made." }
if ($drive -and $drive.Free -lt 65GB) {
    throw "Less than 65 GB free on $driveRoot. Choose another VmDirectory."
}
$virtualDiskPath = Join-Path $vmFullPath ($VmName + '.vhdx')
if (Test-Path -LiteralPath $virtualDiskPath) {
    throw "VHDX path already exists: $virtualDiskPath. No changes made."
}
New-Item -ItemType Directory -Force -Path $vmFullPath | Out-Null
Write-Host "Creating Gen 2 Hyper-V guest $VmName ..."
New-VM -Name $VmName -Generation 2 -MemoryStartupBytes 4GB -NewVHDPath $virtualDiskPath -NewVHDSizeBytes 80GB -Path $vmFullPath | Out-Null
Set-VMProcessor -VMName $VmName -Count 2
Set-VMFirmware -VMName $VmName -EnableSecureBoot On
Set-VMKeyProtector -VMName $VmName -NewLocalKeyProtector
Enable-VMTPM -VMName $VmName
Add-VMDvdDrive -VMName $VmName -Path $iso | Out-Null
$dvd = Get-VMDvdDrive -VMName $VmName
Set-VMFirmware -VMName $VmName -FirstBootDevice $dvd
# No network or host-sharing by default: leave the laboratory isolated.
Write-Host "Created an ISOLATED VM without network or host drive sharing." -ForegroundColor Green
Write-Host "Virtual TPM and Secure Boot: enabled for Windows 11 setup."
Write-Host "Start and install Windows manually in Hyper-V Manager:"
Write-Host "  Start-VM -Name '$VmName'"
Write-Host "  vmconnect.exe localhost '$VmName'"
Write-Host "AFTER installing Windows, create a checkpoint before any driver test."
Write-Host "Do not change host Secure Boot or HVCI."
Write-Host "=== END ==="
