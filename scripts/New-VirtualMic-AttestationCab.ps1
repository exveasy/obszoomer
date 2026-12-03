# Builds and verifies an UNSIGNED attestation CAB for Microsoft Hardware Partner Center.
# Run on Windows GitHub Actions AFTER InfVerif/Inf2Cat and the Release kernel build.
# Never signs, installs or runs the driver. This CAB CANNOT be submitted until
# it is signed using an authorized organization certificate.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [string]$DriverPackage,
    [Parameter(Mandatory=$true)] [string]$PdbFile,
    [string]$OutputDir = "dist/obs-virtual-mic-attestation"
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$source = (Resolve-Path -LiteralPath $DriverPackage -ErrorAction Stop).Path
$pdb = (Resolve-Path -LiteralPath $PdbFile -ErrorAction Stop).Path
$destination = [System.IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force $destination | Out-Null
$staging = Join-Path $destination 'OBSVirtualMic'
New-Item -ItemType Directory -Force $staging | Out-Null

$names = @('obs-virtual-mic.sys', 'obs-virtual-mic.inf', 'obs-virtual-mic.cat')
foreach ($name in $names) {
    $file = Join-Path $source $name
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Missing driver package file $file"
    }
    Copy-Item -LiteralPath $file -Destination (Join-Path $staging $name) -Force
}
Copy-Item -LiteralPath $pdb -Destination (Join-Path $staging 'obs-virtual-mic.pdb') -Force

$expectedFiles = @('obs-virtual-mic.sys','obs-virtual-mic.inf','obs-virtual-mic.cat','obs-virtual-mic.pdb')
$ddfPath = Join-Path $destination 'Submission.ddf'
$cabName = 'obs-virtual-mic-attestation-UNSIGNED.cab'
# MakeCab directive file: keep all driver files in one non-root subfolder
# as required by the Microsoft Hardware Dashboard submission format.
$ddf = @(
    '.OPTION EXPLICIT'
    '.Set CabinetFileCountThreshold=0'
    '.Set FolderFileCountThreshold=0'
    '.Set FolderSizeThreshold=0'
    '.Set MaxCabinetSize=0'
    '.Set MaxDiskFileCount=0'
    '.Set MaxDiskSize=0'
    '.Set CompressionType=MSZIP'
    '.Set Cabinet=on'
    '.Set Compress=on'
    ".Set CabinetNameTemplate=$cabName"
    '.Set DiskDirectoryTemplate=Disk1'
    '.Set DestinationDir=OBSVirtualMic'
)
foreach ($name in $expectedFiles) {
    $fullPath = Join-Path $staging $name
    $ddf += '"' + $fullPath + '"'
}
Set-Content -LiteralPath $ddfPath -Value $ddf -Encoding Ascii

Push-Location $destination
try {
    & makecab.exe /F $ddfPath
    if ($LASTEXITCODE -ne 0) { throw "MakeCab.exe failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
}

$cabPath = Join-Path (Join-Path $destination 'Disk1') $cabName
if (-not (Test-Path -LiteralPath $cabPath -PathType Leaf)) {
    throw "MakeCab.exe did not produce expected CAB: $cabPath"
}
# Expand CAB to a temporary directory, verify EXACT filename set and file
# integrity. No driver execution or Windows device installation occurs.
$extractDir = Join-Path $destination 'verify-extracted'
if (Test-Path -LiteralPath $extractDir) { Remove-Item -LiteralPath $extractDir -Recurse -Force }
New-Item -ItemType Directory -Force $extractDir | Out-Null
& expand.exe '-F:*' $cabPath $extractDir
if ($LASTEXITCODE -ne 0) { throw "Expand.exe failed with exit code $LASTEXITCODE" }
$expanded = @(Get-ChildItem -LiteralPath $extractDir -File -Recurse)
if ($expanded.Count -ne $expectedFiles.Count) {
    throw "Wrong file count in CAB: expected $($expectedFiles.Count), got $($expanded.Count)"
}
foreach ($name in $expectedFiles) {
    $matches = @($expanded | Where-Object { $_.Name -ieq $name })
    if ($matches.Count -ne 1) { throw "CAB is missing or duplicates $name" }
    $expectedHash = (Get-FileHash -LiteralPath (Join-Path $staging $name) -Algorithm SHA256).Hash
    $actualHash = (Get-FileHash -LiteralPath $matches[0].FullName -Algorithm SHA256).Hash
    if ($expectedHash -ne $actualHash) { throw "CAB file checksum mismatch: $name" }
}
Remove-Item -LiteralPath $extractDir -Recurse -Force
Write-Host "CAB archive verified: $cabPath"
Write-Host "WARNING: CAB is UNSIGNED. Not approved for installation or submission."
Get-FileHash -LiteralPath $cabPath -Algorithm SHA256 | Format-List
if ($env:GITHUB_STEP_SUMMARY) {
    @"
### OBS Virtual Mic — Microsoft attestation CAB
- Unsigned CAB: **created and verified**
- Contents: SYS, INF, CAT, PDB (single OBSVirtualMic subfolder)
- The CAB has **no developer certificate signature**, and is **NOT submitted** to Microsoft.
- The driver has **not** been proven safe under kernel execution, HVCI or real audio capture.
"@ | Out-File -LiteralPath $env:GITHUB_STEP_SUMMARY -Append -Encoding utf8
}
