#!/usr/bin/env python3
"""Minimal bounds-safety fix applied to a temporary upstream clone in CI.

Never installs or loads the Windows driver. Ensures the kernel has mapped enough
bytes for the entire audio ring before reading shared memory headers or samples.
"""
from pathlib import Path
import sys

project = Path(sys.argv[1] if len(sys.argv) > 1 else "virtualmic")
path = project / "driver/src/Ipc.cpp"
content = path.read_text(encoding="utf-8")
anchor = """    /* ── Validate shared memory header ─────────────────────────────────────── */
    POBSVM_SHARED_HEADER hdr = OBSVM_HDR(mmfView);"""
patch = """    /*
     * Do not interpret even the MMF header until the mapped region is large
     * enough for the entire fixed-size protocol layout. An untrusted client
     * can create a mapping with the expected name but insufficient length.
     */
    if (viewSize < OBSVM_MMF_TOTAL_BYTES)
    {
        KdPrint(("[OBSVirtualMic] MMF mapping too small: %zu (expected %lu)\\n",
                 viewSize, (ULONG)OBSVM_MMF_TOTAL_BYTES));
        MmUnmapViewInSystemSpace(mmfView);
        ObDereferenceObject(sectionObject);
        CompleteIoctlWithResponse(Irp, OBSVM_ERR_INVALID_FORMAT,
                                  OBSVM_PROTOCOL_VERSION, OBSVM_DRIVER_VERSION);
        return STATUS_INVALID_BUFFER_SIZE;
    }

""" + anchor

if "if (viewSize < OBSVM_MMF_TOTAL_BYTES)" in content:
    print("MMF view bounds check already present; no changes needed.")
elif content.count(anchor) != 1:
    raise SystemExit("ERROR: Unexpected upstream Ipc.cpp layout. Refusing blind patch.")
else:
    path.write_text(content.replace(anchor, patch), encoding="utf-8")
    print("Applied CI-only safety patch: verify mapped MMF size before dereferencing.")

assert "if (viewSize < OBSVM_MMF_TOTAL_BYTES)" in path.read_text(encoding="utf-8")
