#!/usr/bin/env python3
"""Static release-readiness audit of upstream OBS Virtual Mic kernel driver.

This is deliberately distinct from build / INF / catalog validation.
A green compilation does not certify kernel security, lifetime safety, driver
loading or endpoint discovery. Findings are also written to GitHub job summary.
"""
from pathlib import Path
import os
import sys

project = Path(sys.argv[1] if len(sys.argv) > 1 else "virtualmic")
driver = (project / "driver/src/Driver.cpp").read_text(encoding="utf-8")
ipc = (project / "driver/src/Ipc.cpp").read_text(encoding="utf-8")
inf = (project / "driver/inf/obs-virtual-mic.inf").read_text(encoding="utf-8")
headers = (project / "driver/include/ObsvmShared.h").read_text(encoding="utf-8")

findings = []
def flag(severity, name, explanation):
    findings.append((severity, name, explanation))

if "if (viewSize < OBSVM_MMF_TOTAL_BYTES)" not in ipc:
    flag("BLOCKER", "Mapped section size", "No explicit minimum MMF view-size check before reading ring buffer.")
else:
    print("PASS: minimum mapped audio section length is checked.")

if "IoCreateDeviceSecure(" not in ipc or "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;IU)" not in ipc:
    flag("BLOCKER", "Named control device ACL", "Named IPC device must use IoCreateDeviceSecure with explicit interactive-users limited SDDL.")
else:
    print("PASS: named IPC device has an explicit IoCreateDeviceSecure ACL.")

if "PVOID       mmfView = g_Ctx.MmfView;" in ipc or "resp->BufferFillPct = 0u;" not in ipc:
    flag("BLOCKER", "GET_STATUS lifetime", "Status IOCTL must not read a mapped MMF pointer while disconnect can unmap it.")
else:
    print("PASS: status IOCTL does not dereference a stale MMF pointer; BufferFillPct temporarily unavailable.")

if "METHOD_BUFFERED, FILE_ANY_ACCESS" in headers:
    flag("BLOCKER", "IOCTL access bits", "State-changing IOCTLs still allow FILE_ANY_ACCESS; enforce a read/write access requirement.")
elif "FILE_READ_ACCESS | FILE_WRITE_ACCESS" not in headers:
    flag("BLOCKER", "IOCTL access bits", "Connect/disconnect IOCTLs do not require both read and write access.")
else:
    print("PASS: connect/disconnect have explicit read/write IOCTL access masks.")

if "A;;GRGW;;;WD" in inf:
    flag("REVIEW", "INF Everyone permissions", "INF requests read/write to Everyone (WD). Review scope and least-privilege intent.")

if ("g_PreviousAvStreamUnload = DriverObject->DriverUnload;" not in driver or
    "g_PreviousAvStreamUnload(DriverObject);" not in driver):
    flag("BLOCKER", "AVStream unload chaining", "Custom unload routine fails to preserve or invoke the original AVStream unload handler.")
else:
    print("PASS: original AVStream unload callback is chained.")

if "if (!NT_SUCCESS(status)) sessionId = 0;" in ipc:
    flag("BLOCKER", "Session ID fallback", "Unknown requestor session is silently treated as session zero.")
elif 'CONNECT rejected: unknown requestor session' not in ipc:
    flag("REVIEW", "Session ID failure policy", "Review behavior when requestor session lookup fails.")
else:
    print("PASS: missing requestor session no longer falls back to session zero.")

# Remaining concurrency risks must be resolved by code review and runtime
# verification before any production installation. These cannot be certified
# by regex checks or a successful compiler run.
if "KsPinAttemptProcessing(pin, FALSE);" in ipc:
    flag("REVIEW", "Audio pin lifetime", "Worker thread uses a KS pin after releasing AudioPinLock. Confirm reference/lifetime synchronization against PinClose/Remove.")
if "if (state != ObsvmStateDisconnected)" in ipc:
    flag("REVIEW", "Connection state race", "Connection state is checked before MMF mapping without an atomic Connecting transition. Concurrent CONNECT IOCTLs need review.")

print("")
blockers = sum(s == "BLOCKER" for s, _, _ in findings)
if blockers:
    print("STATIC SECURITY GATE: FAILED (unresolved blockers)")
elif findings:
    print("STATIC SECURITY GATE: PASSED; REVIEW ITEMS REMAIN; NOT RELEASE APPROVED")
else:
    print("STATIC SECURITY GATE: PASSED; NOT A DRIVER SECURITY CERTIFICATION")
for sev, name, why in findings:
    print(f"{sev}: {name} - {why}")

summary = os.environ.get("GITHUB_STEP_SUMMARY")
if summary:
    lines = [
        "## OBS Virtual Mic - driver release-readiness audit",
        "",
        "**NOT APPROVED FOR INSTALLATION**: static review does not test kernel execution, Windows endpoint enumeration or actual sound.",
        "",
        f"Detected {sum(s == 'BLOCKER' for s, _, _ in findings)} blockers and {sum(s == 'REVIEW' for s, _, _ in findings)} additional review items.",
        "",
        "| Severity | Area | Finding |",
        "|---|---|---|",
    ]
    for sev, name, why in findings:
        lines.append(f"| {sev} | {name} | {why} |")
    lines += [
        "",
        "Passing the separate CI build, InfVerif and Inf2Cat is **not** release approval.",
        "A properly signed driver and isolated end-to-end testing are still required.",
    ]
    with open(summary, "a", encoding="utf-8") as file:
        file.write("\n".join(lines) + "\n")

# Fail CI if any known critical static finding remains. A passing result still
# does NOT indicate a secure, working or signed Windows kernel driver.
if blockers:
    sys.exit(1)
