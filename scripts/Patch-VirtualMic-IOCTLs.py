#!/usr/bin/env python3
"""Patch the same OBS Virtual Mic IOCTL wire codes in user-mode AND kernel-mode.
Use for both builds so the DLL and SYS always agree. No installation or signing.
Fails closed if the pinned upstream headers change.
"""
from pathlib import Path
import sys

project = Path(sys.argv[1] if len(sys.argv) > 1 else "virtualmic")
user_path = project / "shared/include/obs_virtual_mic/IpcConstants.h"
kernel_path = project / "driver/include/ObsvmShared.h"
user = user_path.read_text(encoding="utf-8")
kernel = kernel_path.read_text(encoding="utf-8")

# CTL_CODE 'access' bits are enforced by the Windows I/O manager against the
# rights granted when OBS opens its handle (GENERIC_READ | GENERIC_WRITE).
# CONNECT and DISCONNECT modify kernel state => require both read+write.
# GET_STATUS is read-only => require read.
user_replacements = {
    "kDeviceType, 0x800, METHOD_BUFFERED, FILE_ANY_ACCESS)":
        "kDeviceType, 0x800, METHOD_BUFFERED, (FILE_READ_ACCESS | FILE_WRITE_ACCESS))",
    "kDeviceType, 0x801, METHOD_BUFFERED, FILE_ANY_ACCESS)":
        "kDeviceType, 0x801, METHOD_BUFFERED, (FILE_READ_ACCESS | FILE_WRITE_ACCESS))",
    "kDeviceType, 0x802, METHOD_BUFFERED, FILE_ANY_ACCESS)":
        "kDeviceType, 0x802, METHOD_BUFFERED, FILE_READ_ACCESS)",
}
kernel_replacements = {
    "CTL_CODE(OBSVM_DEVICE_TYPE, 0x800, METHOD_BUFFERED, FILE_ANY_ACCESS)":
        "CTL_CODE(OBSVM_DEVICE_TYPE, 0x800, METHOD_BUFFERED, (FILE_READ_ACCESS | FILE_WRITE_ACCESS))",
    "CTL_CODE(OBSVM_DEVICE_TYPE, 0x801, METHOD_BUFFERED, FILE_ANY_ACCESS)":
        "CTL_CODE(OBSVM_DEVICE_TYPE, 0x801, METHOD_BUFFERED, (FILE_READ_ACCESS | FILE_WRITE_ACCESS))",
    "CTL_CODE(OBSVM_DEVICE_TYPE, 0x802, METHOD_BUFFERED, FILE_ANY_ACCESS)":
        "CTL_CODE(OBSVM_DEVICE_TYPE, 0x802, METHOD_BUFFERED, FILE_READ_ACCESS)",
}

def strict_replace(text, replacements, label):
    for before, after in replacements.items():
        if before in text:
            if text.count(before) != 1:
                raise RuntimeError(f"Unexpected duplicate IOCTL: {label}: {before}")
            text = text.replace(before, after)
        elif after not in text:
            raise RuntimeError(f"Pinned upstream IOCTL changed: {label}: {before}")
    return text

user = strict_replace(user, user_replacements, "user-mode")
kernel = strict_replace(kernel, kernel_replacements, "kernel-mode")

# Header can be used without winioctl.h; supply Windows' standard access constants.
marker = "#ifndef FILE_ANY_ACCESS\n#define FILE_ANY_ACCESS 0\n#endif\n"
additional = (
    marker + "\n"
    "#ifndef FILE_READ_ACCESS\n#define FILE_READ_ACCESS 0x0001\n#endif\n\n"
    "#ifndef FILE_WRITE_ACCESS\n#define FILE_WRITE_ACCESS 0x0002\n#endif\n"
)
if "#define FILE_READ_ACCESS" not in user:
    if user.count(marker) != 1:
        raise RuntimeError("Unexpected user-mode IOCTL header; access macro anchor absent")
    user = user.replace(marker, additional, 1)

user_path.write_text(user, encoding="utf-8")
kernel_path.write_text(kernel, encoding="utf-8")
print("IOCTL access bits hardened consistently on OBS DLL and driver: CONNECT/DISCONNECT read+write, STATUS read.")
