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

if "IoCreateDevice(" in ipc and "IoCreateDeviceSecure(" not in ipc:
    flag("BLOCKER", "Named control device ACL", "Standalone named IPC device uses IoCreateDevice without an explicit secure descriptor; INF PnP device ACL might not apply to this control device.")

if "PVOID       mmfView = g_Ctx.MmfView;" in ipc and "if (mmfView)" in ipc:
    flag("BLOCKER", "GET_STATUS lifetime", "Status IOCTL snapshots MMF pointer under a spinlock but dereferences it after releasing the lock; disconnect can unmap concurrently.")

if "FILE_ANY_ACCESS" in headers:
    flag("REVIEW", "IOCTL access bits", "Connect, disconnect and status IOCTLs specify FILE_ANY_ACCESS. Verify access checks and owner/session authorization.")

if "A;;GRGW;;;WD" in inf:
    flag("REVIEW", "INF Everyone permissions", "INF requests read/write to Everyone (WD). Review scope and least-privilege intent.")

if "DriverObject->DriverUnload = ObsvmDriverUnloadImpl;" in driver:
    flag("REVIEW", "AVStream unload chaining", "Driver overrides AVStream unload pointer. Review that original cleanup cannot be bypassed.")

if "IoGetRequestorSessionId(Irp, &sessionId)" in ipc and "sessionId = 0;" in ipc:
    flag("REVIEW", "Session ID fallback", "On session lookup failure, connection falls back to session zero; consider failing closed.")

print("")
if findings:
    print("RELEASE READINESS: BLOCKED (static review outstanding)")
else:
    print("STATIC CHECKLIST: no predefined findings (not a safety certification)")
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

# Exit 0: the audit intentionally emits a release-readiness report alongside
# the independent build test. It does NOT indicate a secure or working driver.
