# DERMINAL architecture

DERMINAL is a command center for Claude Code terminals. A per-user Windows host process owns the real terminals.
The Windows desktop app and the Android app are clients of that host.

```
 Android app ──WSS (TLS, pinned cert)──► Tailscale 100.x ──┐
                                                           ├─► derminal-host.exe ──ConPTY──► claude.exe (xN)
 Windows app ──WS 127.0.0.1 + local token ─────────────────┘         │
                                                                     ├─ SQLite  %LOCALAPPDATA%\DERMINAL\derminal.db
 claude hooks ──derminal-hook.exe──HTTP 127.0.0.1──────────────────► └─ DPAPI   cert, device secrets, local token
```

## Components

| Path | What |
|---|---|
| `host/` | .NET 10 solution. `Derminal.Host` (console-less WinExe background process), `Derminal.Hook` (tiny exe called by Claude hooks), `Derminal.Host.Tests` (xUnit). |
| `apps/derminal/` | One Flutter app. Windows desktop layout and Android mobile layout share protocol, state and design system. |
| `packaging/windows/` | Inno Setup script. Installs app + host + hook, Start Menu, optional desktop icon, optional startup at login. |
| `packaging/android/` | Signing docs. Keystore lives outside the repo. |
| `scripts/` | Toolchain bootstrap and release build scripts. |
| `releases/` | Built artifacts + SHA256SUMS. Git-ignored except docs. |

## Host

* Single instance per user (named mutex `Local\DERMINAL-Host`). Runs whether or not the desktop window is open.
  The desktop app starts it if it is not running. Startup at login uses `HKCU\...\Run` (opt-in).
* Data dir `%LOCALAPPDATA%\DERMINAL\`: `derminal.db`, `host.json` (local port + DPAPI-protected local token,
  user-only ACL), `cert.pfx.dpapi`, `logs\`.
* Sessions run through ConPTY (`CreatePseudoConsole`). Command: the resolved `claude` executable with
  `--session-id <uuid>` for new sessions or `--resume <uuid>` for resumes, plus `--settings <json>` that adds
  DERMINAL status hooks. The child inherits the user's environment unchanged, so Claude auth, `~/.claude`
  settings, skills, MCP servers and POK/CCR routing apply exactly as in a normal terminal.
* Output: each session keeps a bounded byte ring buffer (default 4 MiB, setting `scrollbackBytes`).
  Offsets are absolute byte counts since session start. Nothing is written to disk.
* Status sources, in priority order: process exit (Stopped / Completed / Error by exit code), hook events
  (SessionStart → running, UserPromptSubmit / PreToolUse → working, Notification `permission_prompt` →
  approval, Notification `idle_prompt` and Stop → waiting), host disconnect. No guessing from output text.
* Model and token usage come only from the session transcript (`transcript_path` given to hooks): last
  assistant `message.model` and summed `message.usage`. If absent, the field is null and the UI shows nothing.
* Discovery:
  * Live external sessions: `~/.claude/sessions/<pid>.json` where the pid is alive. Shown with their
    `status` and `name`. They own their own console, so DERMINAL cannot attach. The UI labels them
    "External · not attachable".
  * Resumable conversations: `~/.claude/projects/*/*.jsonl` (id = file stem, cwd + first user prompt + mtime).
  * Resume is refused if that session id is live (external registry with alive pid, or a DERMINAL session).
* Host restart: running sessions die with the host. Their metadata stays in SQLite as `disconnected` with a
  Resume action (DERMINAL always knows the Claude session id because it assigned it).

## Networking and security

* Local listener: `ws://127.0.0.1:<port>/v1` (port in `host.json`). Auth = local token read from `host.json`.
  Only the same Windows user can read it.
* Remote listener: `wss://<tailscale-ipv4>:47821/v1`, bound only to the address of the Tailscale adapter
  (IPv4 in 100.64.0.0/10). Never `0.0.0.0`. If Tailscale is down, no remote listener exists. The host re-checks
  every 15 s and rebinds on change. Tailscale gives NAT/CGNAT traversal (DERP relays) between Wi-Fi and
  cellular with no port forwarding. TLS uses a host-generated self-signed ECDSA P-256 cert; clients pin its
  SHA-256 fingerprint from pairing. Two layers of encryption: WireGuard + TLS.
* Pairing: desktop asks host for a pairing offer. Host returns a single-use code (128-bit, base32), valid
  5 minutes. QR = `derminal://pair?h=<ip>&p=<port>&fp=<sha256hex>&c=<code>&n=<hostname>`.
  Phone generates a 32-byte device secret (stored with Keystore-backed secure storage), connects, sends
  `pair_request`. Desktop shows the request; the user approves (optionally read-only). Host stores the
  device with the secret DPAPI-protected. Code is burned on first use, approved or not.
* Device auth on each connect: host sends `hello{nonce}`; client sends
  `auth{deviceId, mac = HMAC-SHA256(secret, "derminal-auth-v1|" + deviceId + "|" + nonce)}`.
  Constant-time compare. 5 failed auths from one IP in 60 s → that IP blocked 5 minutes.
* Revocation deletes the secret and closes that device's open connections immediately.
* Control ownership: one controller per session. Input and resize from others are rejected. `take_control`
  moves it (read-only devices never). The desktop app gets control of new sessions it launches.
* Remote clients may start sessions only in directories on the host's approved list (edited on desktop).
* Audit log (SQLite `audit`): pairing offers, approvals, denials, auth failures, connects, disconnects,
  revocations, control changes. Never terminal content.

## Wire protocol v1

Text frames are JSON objects with field `t`. Binary frames carry terminal output. permessage-deflate on.

Binary output frame: `0x01 | sid (16 bytes, UUID big-endian RFC 4122 order) | offset (u64 BE) | bytes`.

Client → host:

| t | fields | notes |
|---|---|---|
| `auth` | `deviceId, mac` | remote only, reply to `hello` |
| `local_auth` | `token` | loopback only |
| `pair_request` | `code, deviceName, platform, secret (base64)` | remote, unauthenticated, only valid while code is live |
| `list` | | reply `sessions` |
| `discover` | | reply `discovered{live[], resumable[]}` |
| `subscribe` | `sid, from` | `from` = next offset client needs; 0 = all available |
| `unsubscribe` | `sid` | |
| `input` | `sid, id (uuid), data (string)` | reply `ack{id}` or `nack{id, reason}`; duplicate id → `ack` without re-sending |
| `resize` | `sid, cols, rows` | controller only |
| `take_control` | `sid` | |
| `create` | `id, cwd, title?, group?` | reply `created{id, sid}` or `error{id}` |
| `resume` | `id, claudeSessionId, cwd` | refused if live |
| `rename` / `pin` / `set_group` | `sid, value` | |
| `close` | `sid, force` | `force=false` fails with `error{reason:"active"}` while working/approval |
| `pair_offer` | | local only; reply `pair_offer{uri, expiresAt}` |
| `pair_decide` | `requestId, approve, readOnly` | local only |
| `devices` / `revoke{deviceId}` / `set_readonly{deviceId, value}` | | local only |
| `settings_get` / `settings_set{...}` | | local only (approved dirs, scrollback, startup) |
| `audit` | `limit` | local only |
| `ping` | `ts` | reply `pong{ts}` |

Host → client: `hello{nonce, hostName, version}`, `auth_ok{deviceId, readOnly}`, `auth_fail`,
`sessions{items[]}`, `session_update{item}`, `session_removed{sid}`, `reset{sid, from}` (requested offset is
gone; replay starts at `from`, client must clear its terminal), `ack`, `nack`, `pair_pending{requestId, deviceName,
platform}` (to local clients), `pair_result{ok, deviceId?, readOnly?}` (to the pairing phone), `error{id?, reason}`,
`revoked`.

Session item: `sid, claudeSessionId, title, cwd, group, pinned, kind ("managed"|"resumed"), status
("starting"|"running"|"working"|"waiting"|"approval"|"completed"|"stopped"|"error"|"disconnected"),
startedAt, lastActivityAt, exitCode?, model?, usage?{input,output,cacheRead,cacheCreate}, controller?, cols, rows,
offset`.

Flow control: per-connection send queue capped at 2 MiB. If a subscriber overflows, the host drops its queued
output and sends `reset{sid, from=current ring start}` followed by a replay. Input is never queued unbounded:
max 64 KiB per `input` frame.

Reconnect (client): exponential backoff 0.5 s → 30 s with jitter, reset after 60 s stable. After reconnect the
client re-subscribes with its last offset. Inputs without an `ack` are shown as "not confirmed" and are never
resent automatically.

## Android specifics

* No push server exists, so notifications (approval needed, turn finished) are posted only while the app
  process holds a connection. Optional "Stay connected" mode runs a foreground service so this keeps working
  in the background, at a battery cost; off by default.
* Biometric lock (optional) via `local_auth`. Secrets in `flutter_secure_storage` (Android Keystore).

## Cost

Tailscale Personal plan is free (verify current terms at tailscale.com/pricing). No server, no hosting.
