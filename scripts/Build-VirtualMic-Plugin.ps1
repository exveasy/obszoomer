# Build OBS Virtual Mic's user-mode OBS plugin. NO audio driver is built or installed.
# This script is designed for GitHub Actions Windows 2022 and Visual Studio 2022.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$template = Join-Path $root '.obs-virtualmic-template'
$upstream = Join-Path $template 'virtualmic'
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null

function Run([string]$exe, [string[]]$arguments) {
    Write-Host ">>> $exe $($arguments -join ' ')" -ForegroundColor Cyan
    & $exe @arguments
    if ($LASTEXITCODE -ne 0) { throw "Command failed ($LASTEXITCODE): $exe $($arguments -join ' ')" }
}

if (Test-Path $template) { Remove-Item -Path $template -Recurse -Force }
Run 'git' @('clone', '--depth', '1', 'https://github.com/obsproject/obs-plugintemplate.git', $template)
Run 'git' @('clone', '--depth', '1', 'https://github.com/R1kkku/OBS-Virtual-Mic-Plugin.git', $upstream)
# Keep DLL and kernel driver on the SAME reviewed upstream source revision.
$upstreamCommit = '2af9dbcc623fe33982085285a1518b8c25da3662'
Run 'git' @('-C', $upstream, 'fetch', '--depth', '1', 'origin', $upstreamCommit)
Run 'git' @('-C', $upstream, 'checkout', '--detach', $upstreamCommit)
$actualCommit = (& git -C $upstream rev-parse HEAD).Trim()
if ($actualCommit -ne $upstreamCommit) { throw "Unexpected OBS Virtual Mic source revision: $actualCommit" }
Write-Host "Pinned OBS Virtual Mic source revision: $actualCommit"
# Must match the kernel driver build: BOTH sides need the same hardened IOCTL values.
Run 'python' @((Join-Path $root 'scripts\Patch-VirtualMic-IOCTLs.py'), $upstream)

# Upstream uses include paths that differ from official OBS libobs development exports.
# Patch only this temporary checkout; the original repository stays unchanged.
$pluginDir = Join-Path $upstream 'plugin'
Get-ChildItem -Path $pluginDir -Recurse -File | Where-Object { $_.Extension -in @('.cpp', '.h') } | ForEach-Object {
    $old = [System.IO.File]::ReadAllText($_.FullName)
    $new = $old.Replace('#include <obs/', '#include <')
    if ($new -ne $old) { [System.IO.File]::WriteAllText($_.FullName, $new, (New-Object System.Text.UTF8Encoding($false))) }
}

# Fix upstream StatusDock.cpp: PluginContext::connect() is [[nodiscard]].
# The return value is intentionally unused because the dock refreshes connection status.
# Patch only the temporary build checkout, not the upstream GitHub repository.
$dockPath = Join-Path $pluginDir 'src\StatusDock.cpp'
$dockCode = [System.IO.File]::ReadAllText($dockPath)
$dockBefore = '        g_context->connect();'
$dockAfter  = '        (void)g_context->connect();'
if (-not $dockCode.Contains($dockBefore)) {
    throw 'Upstream StatusDock.cpp changed; expected nodiscard call not found.'
}
$dockCode = $dockCode.Replace($dockBefore, $dockAfter)
[System.IO.File]::WriteAllText($dockPath, $dockCode, (New-Object System.Text.UTF8Encoding($false)))

# Configure the official OBS plugin template with an extra shared IPC target and original plugin sources.
$cmakePath = Join-Path $template 'CMakeLists.txt'
$cmake = [System.IO.File]::ReadAllText($cmakePath)
$needle = 'target_sources(${CMAKE_PROJECT_NAME} PRIVATE src/plugin-main.c)'
if (-not $cmake.Contains($needle)) { throw "OBS plugin template changed. Cannot locate target_sources patch point." }
$patch = @'
# Original OBS Virtual Mic audio engine + plugin, compiled against the official OBS template.
set(OBS_VIRTUAL_MIC_ENABLE_TESTS OFF CACHE BOOL "Disable dependency-free unit tests in this build" FORCE)
add_subdirectory(virtualmic/shared)
set(OBS_VIRTUAL_MIC_PROTOCOL_VERSION 1)
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/generated/obs_virtual_mic")
configure_file(
  "${CMAKE_CURRENT_SOURCE_DIR}/virtualmic/plugin/include/obs_virtual_mic/PluginVersion.h.in"
  "${CMAKE_CURRENT_BINARY_DIR}/generated/obs_virtual_mic/PluginVersion.h"
  @ONLY
)
target_sources(${CMAKE_PROJECT_NAME} PRIVATE
  virtualmic/plugin/src/plugin_main.cpp
  virtualmic/plugin/src/AudioFilter.cpp
  virtualmic/plugin/src/PluginContext.cpp
  virtualmic/plugin/src/StatusDock.cpp
  virtualmic/plugin/src/StatusDock.h
)
target_link_libraries(${CMAKE_PROJECT_NAME} PRIVATE OBSVirtualMic::ipc)
target_include_directories(${CMAKE_PROJECT_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/virtualmic/plugin/src"
  "${CMAKE_CURRENT_BINARY_DIR}/generated"
)
target_compile_features(${CMAKE_PROJECT_NAME} PRIVATE cxx_std_20)
target_compile_definitions(${CMAKE_PROJECT_NAME} PRIVATE OBSVM_WITH_UI)
set_target_properties(${CMAKE_PROJECT_NAME} PROPERTIES AUTOMOC ON)
if(MSVC)
  target_compile_options(${CMAKE_PROJECT_NAME} PRIVATE /utf-8)
endif()
'@
$cmake = $cmake.Replace($needle, $patch)
[System.IO.File]::WriteAllText($cmakePath, $cmake, (New-Object System.Text.UTF8Encoding($false)))

$buildspecPath = Join-Path $template 'buildspec.json'
$spec = Get-Content $buildspecPath -Raw | ConvertFrom-Json
$spec.name = 'obs-virtual-mic'
$spec.displayName = 'OBS Virtual Mic (experimental)'
$spec.version = '0.1.0'
$spec.author = 'R1kkku (upstream), experimental integration'
$spec.website = 'https://github.com/R1kkku/OBS-Virtual-Mic-Plugin'
[System.IO.File]::WriteAllText($buildspecPath, ($spec | ConvertTo-Json -Depth 40), (New-Object System.Text.UTF8Encoding($false)))

Push-Location $template
try {
    Run 'cmake' @('--preset', 'windows-x64', '-DENABLE_FRONTEND_API:BOOL=ON', '-DENABLE_QT:BOOL=ON')
    Run 'cmake' @('--build', '--preset', 'windows-x64', '--config', 'Release', '--parallel', '4')
} finally {
    Pop-Location
}

$dll = Get-ChildItem -Path (Join-Path $template 'build_x64') -Recurse -File -Filter 'obs-virtual-mic.dll' |
    Where-Object { $_.FullName -match '[\\/]Release[\\/]' } | Select-Object -First 1
if (-not $dll) { throw 'No obs-virtual-mic.dll produced' }
$package = Join-Path $dist 'obs-virtual-mic-plugin-only'
if (Test-Path $package) { Remove-Item $package -Recurse -Force }
$dllDir = Join-Path $package 'obs-plugins\64bit'
New-Item -ItemType Directory -Path $dllDir -Force | Out-Null
Copy-Item $dll.FullName (Join-Path $dllDir 'obs-virtual-mic.dll') -Force
@'
OBS Virtual Mic - experimental OBS plugin ONLY.
Does not include a Windows virtual audio driver.
DO NOT expect a recording device to appear in Windows with this DLL alone.
A properly signed and separately verified driver is required for end-to-end testing.
DO NOT disable Secure Boot or enable Windows test-signing on your everyday PC.
Source: https://github.com/R1kkku/OBS-Virtual-Mic-Plugin
'@ | Set-Content -Path (Join-Path $package 'README.txt') -Encoding utf8
$zip = Join-Path $dist 'obs-virtual-mic-plugin-only-Windows-x64.zip'
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $package '*') -DestinationPath $zip -Force
Write-Host "SUCCESS: $zip" -ForegroundColor Green
