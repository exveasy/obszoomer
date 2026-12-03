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

# Secure standalone named IPC control device: it is NOT the PnP device whose
# registry security is set by the INF. Interactive users need read/write to
# use OBS without running it elevated; only SYSTEM/admins get full control.
ipc_path = project / "driver/src/Ipc.cpp"
ipc = ipc_path.read_text(encoding="utf-8")
if "#include <wdmsec.h>" not in ipc:
    if ipc.count('#include <ntstrsafe.h>') != 1:
        raise SystemExit("ERROR: Unexpected driver includes")
    ipc = ipc.replace('#include <ntstrsafe.h>', '#include <wdmsec.h>\n#include <ntstrsafe.h>', 1)

old_create = """    NTSTATUS status = IoCreateDevice(
        DriverObject,
        0,                              /* no device extension needed           */
        &g_Ctx.IpcDeviceName,
        FILE_DEVICE_UNKNOWN,
        FILE_DEVICE_SECURE_OPEN,
        FALSE,                          /* not exclusive                        */
        &g_Ctx.IpcDevice);"""
new_create = """    /* Explicit ACL for our separately named control device.
     * SY/BA have full control; interactive users have read/write.
     * Do not give the Everyone group broad IOCTL access.
     * Use a private, driver-specific class GUID (not the MEDIA class GUID).
     */
    UNICODE_STRING sddl;
    RtlInitUnicodeString(&sddl,
        L"D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;IU)");
    static const GUID kIpcDeviceClassGuid =
        {0x8cb2154b, 0x7f63, 0x498c, {0xa7, 0xc3, 0x3e, 0x7d, 0x32, 0x7d, 0x43, 0x8f}};

    NTSTATUS status = IoCreateDeviceSecure(
        DriverObject,
        0,                              /* no device extension needed           */
        &g_Ctx.IpcDeviceName,
        FILE_DEVICE_UNKNOWN,
        FILE_DEVICE_SECURE_OPEN,
        FALSE,                          /* not exclusive                        */
        &sddl,
        &kIpcDeviceClassGuid,
        &g_Ctx.IpcDevice);"""
if old_create in ipc:
    ipc=ipc.replace(old_create,new_create,1)
elif new_create not in ipc:
    raise SystemExit("ERROR: Named control device creation has changed upstream")

# Driver status requests previously held a pointer to a mapped section
# beyond the protecting spin lock, while another thread could unmap it.
# The OBS dock uses its own user-mode buffer stat; keep the driver response
# valid, but mark BufferFillPct as unavailable (zero) until a synchronized
# snapshot mechanism is implemented. No kernel dereference is performed here.
old_status = """    OBSVM_STATE state   = g_Ctx.State;
    PVOID       mmfView = g_Ctx.MmfView;
    KeReleaseSpinLock(&g_Ctx.StateLock, irql);"""
new_status = """    OBSVM_STATE state   = g_Ctx.State;
    KeReleaseSpinLock(&g_Ctx.StateLock, irql);"""
if old_status in ipc:
    ipc=ipc.replace(old_status,new_status,1)
elif new_status not in ipc:
    raise SystemExit("ERROR: GET_STATUS state snapshot changed upstream")

old_fill = """    if (mmfView)
    {
        POBSVM_RING_CONTROL ctrl = OBSVM_CTRL(mmfView);
        LONG wr = InterlockedCompareExchange(&ctrl->WritePos, 0, 0);
        LONG rd = InterlockedCompareExchange(&ctrl->ReadPos,  0, 0);
        ULONG used = (ULONG)(wr - rd);
        resp->BufferFillPct = (used * 100u) / OBSVM_MMF_SLOT_COUNT;
    }"""
new_fill = """    /* BufferFillPct is currently unreported (zero); never dereference a
     * potentially-unmapped section from the status handler. The OBS dock
     * separately reads its own user-mode SharedMemoryManager counters. */
    resp->BufferFillPct = 0u;"""
if old_fill in ipc:
    ipc=ipc.replace(old_fill,new_fill,1)
elif new_fill not in ipc:
    raise SystemExit("ERROR: GET_STATUS ring-buffer snapshot changed upstream")

ipc_path.write_text(ipc,encoding="utf-8")

# Windows Driver Kit provides IoCreateDeviceSecure in Wdmsec.lib.
cmake_path=project / "driver/CMakeLists.txt"
cmake=cmake_path.read_text(encoding="utf-8")
# Microsoft attestation CAB requires a matching kernel PDB for crash analysis.
# Release optimizations stay enabled; the linker emits full debug symbols.
debug_linker = 'target_link_options(obs-virtual-mic-driver PRIVATE /DEBUG:FULL /OPT:REF /OPT:ICF)'
if debug_linker not in cmake:
    cmake += '\n# Preserve optimized Release binary, emit full PDB for driver crash analysis.\n'
    cmake += debug_linker + '\n'
link_marker='        WDK::Ntstrsafe  # RtlStringCchPrintfW (safe string formatting in kernel)'
link_new=link_marker + '\n        "' + chr(36) + '{WDK_LIBRARY_DIR}/wdmsec.lib" # IoCreateDeviceSecure'
if link_new not in cmake:
    if cmake.count(link_marker)!=1:
        raise SystemExit("ERROR: Unexpected WDK link setup")
    cmake=cmake.replace(link_marker,link_new,1)
    cmake_path.write_text(cmake,encoding="utf-8")

# The INF should not grant broad access to everyone when no longer needed.
# The ACL of the named IPC control device is set separately above.
inf_path=project / "driver/inf/obs-virtual-mic.inf"
inf=inf_path.read_text(encoding="utf-8")
if '(A;;GRGW;;;WD)' in inf:
    inf=inf.replace('(A;;GRGW;;;WD)','(A;;GRGW;;;IU)')
    inf_path.write_text(inf,encoding="utf-8")

assert "IoCreateDeviceSecure(" in ipc
assert "resp->BufferFillPct = 0u;" in ipc
assert 'wdmsec.lib' in cmake
print("Applied CI-only IPC control ACL and status-memory-lifetime fixes.")


# Fail closed when requestor session cannot be determined. Do NOT fall back to
# session 0 (which might bind to an unrelated service's named objects).
old_session = """    status = IoGetRequestorSessionId(Irp, &sessionId);
    if (!NT_SUCCESS(status)) sessionId = 0; /* fallback: session 0            */
    g_Ctx.SessionId = sessionId;"""
new_session = """    status = IoGetRequestorSessionId(Irp, &sessionId);
    if (!NT_SUCCESS(status))
    {
        KdPrint(("[OBSVirtualMic] CONNECT rejected: unknown requestor session\\n"));
        CompleteIoctlWithResponse(Irp, OBSVM_ERR_MMF_OPEN_FAILED,
                                  OBSVM_PROTOCOL_VERSION, OBSVM_DRIVER_VERSION);
        return status;
    }
    g_Ctx.SessionId = sessionId;"""
ipc = ipc_path.read_text(encoding="utf-8")
if old_session in ipc:
    ipc=ipc.replace(old_session,new_session,1)
elif new_session not in ipc:
    raise SystemExit("ERROR: Unexpected requestor session handling in pinned upstream")
ipc_path.write_text(ipc,encoding="utf-8")

# Preserve the original AVStream unload routine instead of silently replacing
# it and potentially skipping its cleanup. Call it after disposing our IPC
# control device and symbolic link.
driver_path=project / "driver/src/Driver.cpp"
driver=driver_path.read_text(encoding="utf-8")
before_decl = """static VOID ObsvmDriverUnloadImpl(_In_ PDRIVER_OBJECT DriverObject);"""
after_decl = """static VOID ObsvmDriverUnloadImpl(_In_ PDRIVER_OBJECT DriverObject);
static PDRIVER_UNLOAD g_PreviousAvStreamUnload = NULL;"""
if before_decl in driver and "g_PreviousAvStreamUnload" not in driver:
    driver=driver.replace(before_decl,after_decl,1)

before_hook = """    DriverObject->DriverUnload = ObsvmDriverUnloadImpl;"""
after_hook = """    g_PreviousAvStreamUnload = DriverObject->DriverUnload;
    DriverObject->DriverUnload = ObsvmDriverUnloadImpl;"""
if before_hook in driver and after_hook not in driver:
    driver=driver.replace(before_hook,after_hook,1)

before_unload = """    UNREFERENCED_PARAMETER(DriverObject);

    KdPrint(("[OBSVirtualMic] DriverUnload\\n"));"""
after_unload = """    KdPrint(("[OBSVirtualMic] DriverUnload\\n"));"""
if before_unload in driver and after_unload not in driver:
    driver=driver.replace(before_unload,after_unload,1)

before_cleanup = """    ObsvmIpcDestroyDevice();

    /* KS device teardown handled by AVStream via PnP Remove IRP.              */"""
after_cleanup = """    ObsvmIpcDestroyDevice();

    /* Chain to the AVStream unload handler registered by KsInitializeDriver. */
    if (g_PreviousAvStreamUnload)
    {
        g_PreviousAvStreamUnload(DriverObject);
    }"""
if before_cleanup in driver:
    driver=driver.replace(before_cleanup,after_cleanup,1)
elif after_cleanup not in driver:
    raise SystemExit("ERROR: Unexpected driver unload cleanup layout")
if "g_PreviousAvStreamUnload = DriverObject->DriverUnload" not in driver:
    raise SystemExit("ERROR: AVStream unload chaining could not be installed")
driver_path.write_text(driver,encoding="utf-8")
print("Patched AVStream unload chain and fail-closed session lookup (CI only).")
