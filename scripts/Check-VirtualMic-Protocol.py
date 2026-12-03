#!/usr/bin/env python3
"""Read-only static protocol check for the OBS Virtual Mic upstream.
Run after cloning R1kkku/OBS-Virtual-Mic-Plugin. Does not install a driver.
This is a sanity check, not a proof of runtime kernel-driver correctness.
"""
from pathlib import Path
import re
import sys

project = Path(sys.argv[1] if len(sys.argv) > 1 else "virtualmic")
driver = (project / "driver/include/ObsvmShared.h").read_text(encoding="utf-8")
layout = (project / "shared/include/obs_virtual_mic/SharedMemoryLayout.h").read_text(encoding="utf-8")
frame = (project / "shared/include/obs_virtual_mic/AudioFrame.h").read_text(encoding="utf-8")
inf = (project / "driver/inf/obs-virtual-mic.inf").read_text(encoding="utf-8")

def value(source: str, pattern: str, description: str) -> int:
    match = re.search(pattern, source, flags=re.MULTILINE)
    if not match:
        raise RuntimeError(f"Could not identify {description}; upstream source may have changed.")
    return int(match.group(1), 0)

def macro(name: str) -> int:
    return value(driver, rf"^\s*#define\s+{name}\s+(0x[0-9A-Fa-f]+|[0-9]+)", name)

def constant(source: str, name: str) -> int:
    return value(source, rf"\b{name}\s*=\s*(0x[0-9A-Fa-f]+|[0-9]+)", name)

checks = {
    "protocol version": (macro("OBSVM_PROTOCOL_VERSION"), constant(layout, "kProtocolVersion")),
    "magic": (macro("OBSVM_MAGIC"), constant(layout, "kMagic")),
    "sample rate": (macro("OBSVM_SAMPLE_RATE"), constant(frame, "kSampleRate")),
    "channels": (macro("OBSVM_CHANNELS"), constant(frame, "kChannels")),
    "bytes/sample": (macro("OBSVM_BYTES_PER_SAMPLE"), constant(frame, "kBytesPerSample")),
    "frame max samples": (macro("OBSVM_SLOT_MAX_SAMPLES"), constant(frame, "kMaxSamplesPerChannel")),
    "slot count": (macro("OBSVM_MMF_SLOT_COUNT"), constant(layout, "kMmfSlotCount")),
}
errors = []
for title, (kernel, user) in checks.items():
    status = "PASS" if kernel == user else "FAIL"
    print(f"{status}: {title}: driver={kernel} OBS plugin={user}")
    if kernel != user:
        errors.append(title)

# IOCTL Function and access rights must match exactly on both sides.
# This catches a DLL built from an older revision while the kernel driver
# applies new access masks.
user_ioctl = (project / "shared/include/obs_virtual_mic/IpcConstants.h").read_text(encoding="utf-8")
for func, name, access in [
    ("0x800", "Connect", "(FILE_READ_ACCESS | FILE_WRITE_ACCESS)"),
    ("0x801", "Disconnect", "(FILE_READ_ACCESS | FILE_WRITE_ACCESS)"),
    ("0x802", "GetStatus", "FILE_READ_ACCESS"),
]:
    user_expr = f"kDeviceType, {func}, METHOD_BUFFERED, {access}"
    kernel_expr = f"CTL_CODE(OBSVM_DEVICE_TYPE, {func}, METHOD_BUFFERED, {access})"
    if user_expr not in user_ioctl or kernel_expr not in driver:
        errors.append(f"{name} IOCTL access mismatch")
        print(f"FAIL: {name} IOCTL access bits diverge")
    else:
        print(f"PASS: {name} IOCTL access mask matches")

for required in [
    "CatalogFile = obs-virtual-mic.cat",
    "Root\\OBSVirtualMic",
    "AddService = OBSVirtualMicDrv",
    "obs-virtual-mic.sys",
]:
    if required.lower() not in inf.lower():
        errors.append(f"INF expected setting: {required}")
        print(f"FAIL: INF missing {required}")

# Security review warning: WORLD (Everyone) has read/write on driver control device.
# A privileged kernel driver should not be released without a threat-model review.
if "A;;GRGW;;;WD" in inf:
    print("SECURITY REVIEW REQUIRED: INF grants Everyone (WD) generic read/write.")
    print("This may be intended for user-mode OBS access but must be audited before release.")

expected_bytes = 128 + macro("OBSVM_MMF_SLOT_COUNT") * (
    16 + macro("OBSVM_SLOT_MAX_SAMPLES") * macro("OBSVM_CHANNELS") * macro("OBSVM_BYTES_PER_SAMPLE")
)
print(f"Expected MMF byte size from driver constants: {expected_bytes}")

if errors:
    print("Protocol/INF preflight FAILED:", ", ".join(errors), file=sys.stderr)
    sys.exit(1)
print("Protocol and required INF fields pass static consistency checks.")
print("NOTE: These checks do NOT prove Windows device discovery or actual audio capture.")
