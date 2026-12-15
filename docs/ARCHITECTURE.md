# DERMINAL architecture

A per-user Windows host process owns DERMINAL's Claude Code terminals. The Windows desktop app and the Android app connect to that host.

```
 Android app ──WSS (TLS, pinned cert)──► Tailscale 100.x ──┐
                                                           ├─► derminal-host.exe ──ConPTY──► claude.exe (xN)
 Windows app ──WS 127.0.0.1 + local token ─────────────────┘         │
                                                                     ├─ SQLite  %LOCALAPPDATA%\DERMINAL\derminal.db
 claude hooks ──derminal-hook.exe──HTTP 127.0.0.1──────────────────► └─ DPAPI   cert, device secrets, local token
```

## Components

| Path | Purpose |
|---|---|
| `host/` | The .NET 10 solution includes `Derminal.Host`, a WinExe that runs in the background without a console. Claude hooks call the small `Derminal.Hook` executable. `Derminal.Host.Tests` uses xUnit. |
| `apps/derminal/` | One Flutter app serves both platforms. The Windows desktop and Android mobile layouts share a protocol, state, and a design system. |
| `packaging/windows/` | The Inno Setup script installs the app, host, hook, and Start Menu entry. The desktop icon and startup at login are optional. |
| `packaging/android/` | The signing guide describes the keystore. The keystore stays outside the repository. |
| `scripts/` | These scripts set up the toolchain and build releases. |
| `releases/` | This directory holds the build artifacts and SHA256SUMS. Git ignores everything here except the documentation. |

## Host

The named mutex `Local\DERMINAL-Host` limits the host to one instance per user. The desktop app starts the host if it is not running. Closing the window leaves the host running. Users can enable startup at login through `HKCU\...\Run`.

The host keeps its data in `%LOCALAPPDATA%\DERMINAL\`: `derminal.db`, `host.json`, `cert.pfx.dpapi`, and `logs\`. The `host.json` file holds the local port and a local token protected by the Windows Data Protection API. Its access control list restricts access to the current user.

### Sessions

The host starts sessions through ConPTY with `CreatePseudoConsole`. It runs the resolved `claude` executable with `--session-id <uuid>` for a new session or `--resume <uuid>` to resume one. It passes `--settings <json>` to add DERMINAL status hooks. The child process inherits the user's environment unchanged. Claude authentication, `~/.claude` settings, skills, MCP servers, and POK/CCR routing work as they do in a normal terminal.

Each session keeps its terminal output in a bounded ring buffer. The `scrollbackBytes` setting defaults to 4 MiB. Offsets count bytes from the start of the session. The host never writes terminal output to disk.

The host checks status sources in this order:

* On process exit, the exit code determines the status: Stopped, Completed, or Error.
* Hook events set the status while the process runs. SessionStart sets running. UserPromptSubmit and PreToolUse each set working. A Notification with `permission_prompt` sets approval. Either a Notification with `idle_prompt` or a Stop event sets waiting.
* A host disconnect has the lowest priority.

The host never infers status from terminal text. Its only source for the model and token usage is the session transcript. Hooks receive its path in `transcript_path`. The host takes the last assistant `message.model` and sums `message.usage`. If a value is absent, the corresponding field is null in the host. The client shows nothing for that field.

### Discovery and restart

The host finds live external sessions in `~/.claude/sessions/<pid>.json` and checks that the process is still running. The app shows each session's `status` and `name` with the label "External · not attachable". DERMINAL cannot attach because each session owns its console.

The host finds resumable conversations in `~/.claude/projects/*/*.jsonl`. The file stem gives the conversation ID. Discovery includes the working directory `cwd`, the first user prompt, and the modification time `mtime`. The host refuses to resume a live session ID, whether it belongs to a DERMINAL session or to an external registry entry with a live process.

Running sessions end with the host. After a host restart, SQLite retains their metadata with the status `disconnected`. DERMINAL offers the Resume action because it assigned the Claude session ID.

## Networking and security

### Connections

Local clients connect to `ws://127.0.0.1:<port>/v1`. They read the port and the local authentication token from `host.json`. Only the same Windows user can read that file.

The remote listener at `wss://<tailscale-ipv4>:47821/v1` binds only to the Tailscale adapter's IPv4 address in 100.64.0.0/10. It never binds to `0.0.0.0`. The host checks the address every 15 seconds and rebinds when it changes. When Tailscale is down, the host has no remote listener.

Tailscale connects Wi-Fi and cellular devices across network address translation, including carrier-grade translation, without port forwarding. It can use DERP relays for these connections. WireGuard and TLS both encrypt the connection. The host generates a self-signed ECDSA P-256 certificate for TLS. Clients pin its SHA-256 fingerprint from pairing.

### Pairing and authentication

The desktop app asks the host for a pairing offer. The host returns a single-use 128-bit base32 code valid for 5 minutes. The QR code contains `derminal://pair?h=<ip>&p=<port>&fp=<sha256hex>&c=<code>&n=<hostname>`.

The phone generates a 32-byte device secret and stores it in Keystore-backed secure storage. It connects and sends `pair_request`. The desktop app shows the request for approval. The user can grant read-only access. On approval, the host stores the device and protects its secret with the Windows Data Protection API. The first pairing attempt consumes the code even if the user denies the request.

Each time a paired device connects, the host sends `hello{nonce}`. The client replies with `auth{deviceId, mac = HMAC-SHA256(secret, "derminal-auth-v1|" + deviceId + "|" + nonce)}`. The host compares authentication codes in constant time. After 5 failed attempts from one IP address in 60 seconds, the host blocks that address for 5 minutes.

### Access and audit

Revoking a device deletes its secret and immediately closes its open connections.

Only one client at a time controls a session. The host rejects input and resize requests from other clients. A client with write access can use `take_control` to take over. Read-only devices cannot take control. The desktop app gets control of new sessions it starts.

Remote clients can start sessions only in directories on the host's approved list. The user edits that list on the desktop.

The SQLite `audit` log records pairing offers, approvals, denials, authentication failures, connections, disconnections, revocations, and control changes. It never records terminal content.

## Wire protocol v1

Text frames carry JSON objects with the field `t`. The protocol supports permessage-deflate. Binary frames carry terminal output in the form `0x01 | sid (16 bytes, UUID big-endian RFC 4122 order) | offset (u64 BE) | bytes`.

Clients send these messages to the host:

| t | Fields | Notes |
|---|---|---|
| `auth` | `deviceId, mac` | Only remote clients send this reply to `hello`. |
| `local_auth` | `token` | Use only on loopback. |
| `pair_request` | `code, deviceName, platform, secret (base64)` | An unauthenticated remote client can pair only while the code is valid. |
| `list` | | The host replies with `sessions`. |
| `discover` | | The host replies with `discovered{live[], resumable[]}`. |
| `subscribe` | `sid, from` | Set `from` to the next offset the client needs. Use 0 for all available output. |
| `unsubscribe` | `sid` | |
| `input` | `sid, id (uuid), data (string)` | The host replies with `ack{id}` or `nack{id, reason}`. For a duplicate accepted id, it sends `ack` without writing the input again. |
| `resize` | `sid, cols, rows` | Only the controller can resize the terminal. |
| `take_control` | `sid` | |
| `create` | `id, cwd, title?, group?` | The host replies with `created{id, sid}` or `error{id}`. |
| `resume` | `id, claudeSessionId, cwd` | The host refuses to resume a live session. |
| `rename` / `pin` / `set_group` | `sid, value` | |
| `close` | `sid, force` | With `force=false`, the host replies with `error{reason:"active"}` if the status is working or approval. |
| `pair_offer` | | Only local clients can send this request. The host replies with `pair_offer{uri, expiresAt}`. |
| `pair_decide` | `requestId, approve, readOnly` | Only local clients can decide a request. |
| `devices` / `revoke{deviceId}` / `set_readonly{deviceId, value}` | | Only local clients can manage devices. |
| `settings_get` / `settings_set{...}` | | Only local clients can request or change settings for approved directories, scrollback, and startup. |
| `audit` | `limit` | Only local clients can request the audit log. |
| `ping` | `ts` | The host replies with `pong{ts}`. |

The host sends these messages to clients:

* `hello{nonce, hostName, version}`, `auth_ok{deviceId, readOnly}`, `auth_fail`
* `sessions{items[]}`, `session_update{item}`, `session_removed{sid}`
* `reset{sid, from}` tells the client that the requested offset is no longer available. The client must clear its terminal. Replay starts at `from`.
* `ack`, `nack`
* `pair_pending{requestId, deviceName,
platform}` goes to local clients. `pair_result{ok, deviceId?, readOnly?}` goes to the pairing phone.
* `error{id?, reason}`, `revoked`

A session item has these fields: `sid, claudeSessionId, title, cwd, group, pinned, kind ("managed"|"resumed"), status
("starting"|"running"|"working"|"waiting"|"approval"|"completed"|"stopped"|"error"|"disconnected"),
startedAt, lastActivityAt, exitCode?, model?, usage?{input,output,cacheRead,cacheCreate}, controller?, cols, rows,
offset`.

### Flow control and reconnects

Each connection has a send queue limited to 2 MiB. If a subscriber's queue overflows, the host drops its queued output. It sends `reset{sid, from=current ring start}` and replays the available output. The host limits queued input. Each `input` frame can carry at most 64 KiB.

The client retries with exponential backoff from 0.5 seconds to 30 seconds, with jitter. It resets the delay after 60 seconds of stable connection. After reconnecting, the client subscribes again from its last offset. It marks input that lacks an `ack` as "not confirmed". It never resends that input automatically.

## Android

DERMINAL has no push server. The Android app posts notifications when a session needs approval or a turn finishes, but only while the app process holds a connection. The design calls for an optional "Stay connected" foreground service, off by default. Keeping notifications active in the background would use more battery power.

Users can enable a biometric lock through `local_auth`. The app stores secrets in `flutter_secure_storage`, which uses Android Keystore.

## Cost

The Tailscale Personal plan is free. Check the current terms at tailscale.com/pricing. DERMINAL needs no separate server or hosting.
