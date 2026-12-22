# /reset verification run, 2026-12-17

`/reset` is a Claude Code project command defined in `Z:/DERMINAL/.claude/commands/reset.md`. It runs `scripts/reset-derminal.ps1` to restart the DERMINAL client and host, resume saved Claude conversations via the host's `resume` protocol, and check CCR at `127.0.0.1:3456` without changing it.

## Dry run before reset (exit code 0)

```text
Sessions (list): 3 live, 3 restorable
  b51ca9ab-0579-4641-82eb-e85f363ad3e3 [resumed]: restorable
  493994ee-f177-47c8-b05e-e582d1e7a828 [resumed]: restorable
  fe5af887-a482-4764-b1f9-5a42ecde47d5 [resumed]: restorable
CCR 127.0.0.1:3456 reachable: yes
Would close: derminal.exe(6668) derminal-host.exe(36400) conhost.exe(4048,38576,29848,38612,19028,24088,40876,22992,19928) claude.exe(36112,35792,26720) python.exe(26492,40552,38424,14004,6524,26772,32304,25904,38412) uvx.exe(37916,19760,5096) uv.exe(32276,33488,42044) windows-mcp.exe(2412,39584,26408)
Would relaunch: Z:\DERMINAL\releases\staging\f06e83c5c19645b18a15686c54517ddb\package\derminal.exe
would proceed
```

## Real reset, run once (exit code 0)

```text
Result:
  Closed (graceful): derminal.exe(6668) derminal-host.exe(36400) conhost.exe(4048,38576,29848,38612,19028,24088,40876,22992,19928) claude.exe(36112,35792,26720) python.exe(26492,40552,38424,14004,6524,26772,32304,25904,38412) uvx.exe(37916,19760,5096) uv.exe(32276,33488,42044) windows-mcp.exe(2412,39584,26408)
  Closed (forced): none
  Restarted: Z:\DERMINAL\releases\staging\f06e83c5c19645b18a15686c54517ddb\package\derminal.exe (PID 37552); derminal-host.exe (PID 2456, version 1.0.0)
  Sessions restored: 3/3
  CCR 127.0.0.1:3456 reachable: yes
```

## Independent checks after reset

```text
derminal.exe 37552 and derminal-host.exe 2456 running from the same staging package
claude.exe 23712, 16112, 27296 children of host 2456
{"version":"1.0.0","running":true,"sessions":3}
CCR listener 127.0.0.1:3456 OwningProcess 19644 (same PID as before the reset)
```

## Status

| Status | Item |
| --- | --- |
| Tested + Passed | PowerShell parse |
| Tested + Passed | Dry run before and after (exit 0) |
| Tested + Passed | One real reset (exit 0, 3/3 restored, 0 forced) |
| Tested + Passed | CCR listener PID unchanged (19644) |
| Tested + Passed | Host test suite 81/81 |
| Tested + Passed | Exit-2 (unrestorable sessions) and exit-3 (CCR down) safeguards on isolated fixtures |
| Tested + Passed | Force-close timeout with simulated handles |
| Not tested | Live forced termination (not needed) |
| Not tested | Installed 1.2.1 runtime (the running staging 1.0.0 was kept) |
| Not tested | Flutter tests (Flutter not on PATH) |
| Not tested | Fresh CCR routing per model request (no model request was sent after the reset, so which route the new sessions use was not observed) |
