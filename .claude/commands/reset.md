---
description: Restart DERMINAL on the same build and resume live Claude conversations through the existing CCR.
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File Z:/DERMINAL/scripts/reset-derminal.ps1 $ARGUMENTS` from outside DERMINAL. Accept only `-DryRun`, `-TimeoutSeconds` with an integer, and an explicitly approved `-AcceptUnrestorable`. Show the output verbatim and report the exit code.

On exit 2, list the unrestorable sessions and ask the user before rerunning with `-AcceptUnrestorable`. On exit 3, report that CCR is down and stop. Never start, stop, or change CCR.
