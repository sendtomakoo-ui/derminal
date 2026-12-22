# DERMINAL architecture

A per-user Windows host owns DERMINAL's Claude Code terminals. The Windows desktop app and the Android app connect to that host.

```text
 Android app ──WSS (pinned TLS)──► Tailscale ──────────────┐
                                                           ├─► derminal-host.exe ──ConPTY──► Claude Code
 Windows app ──WS 127.0.0.1 + local token ─────────────────┘         │
                                                                     ├─ SQLite  %LOCALAPPDATA%\DERMINAL\derminal.db
 Claude hooks ──derminal-hook.exe──HTTP 127.0.0.1──────────────────► └─ DPAPI   cert, device secrets, local token
```

## Components

| Path | Purpose |
|---|---|
| `host/` | The .NET 10 solution includes the background `Derminal.Host`, the `Derminal.Hook` executable and xUnit tests in `Derminal.Host.Tests`. |
| `apps/derminal/` | One Flutter app serves both platforms. The Windows desktop and Android mobile layouts share a protocol, state and a design system. |
| `packaging/windows/` | Inno Setup installs the app, host, hook and Start menu entry. The desktop icon and host startup at login are optional. |
| `packaging/android/` | The signing guide describes the external keystore. Keep signing files outside the repository. |
| `scripts/build-release.ps1` | Builds and packages the Windows and Android clients. See [release build](../releases/BUILD.md). |
| `releases/` | Local artifacts and `SHA256SUMS.txt`. Git ignores everything here except the Markdown documentation. |

## Host

The named mutex `Local\DERMINAL-Host` prevents a second host in the same Windows session. The desktop app looks for a running host before starting one. Closing the window normally hides it in the tray. **Quit app only** leaves the host running; **Stop host** ends its live terminals. See [upgrade precautions](../releases/INSTALL.md) before replacing either executable. Startup at login uses the current user's Windows Run key.

The host keeps `derminal.db`, `hooks.json`, `host.json`, `cert.pfx.dpapi` and `logs\` in `%LOCALAPPDATA%\DERMINAL\`. The `host.json` file holds the local port and a token protected by the Windows Data Protection API (DPAPI). The host restricts directory access to the current user.

### Sessions

The host starts sessions through ConPTY. Launch holds the session lock until publication or rollback. This can briefly delay other sessions, but prevents a duplicate resume, a missed startup hook or shutdown overlooking a starting process. For managed and resumed sessions it resolves `claude.exe`, `claude.cmd` or `claude.bat` and passes `--session-id <uuid>` for a new session or `--resume <uuid>` to resume one. The `--settings` argument points to `hooks.json`. The child inherits the host environment with a session ID, hook port and session-specific hook token added.

`powershellClaude` starts Windows PowerShell with `-NoExit` in the user's home directory, or in the conversation's directory for `resume`. Remote launches require approval before directory resolution and again for the resolved target. The host installs a shell-local `claude` function that forwards arguments and piped input to the resolved CLI with `--settings`. If the profile defines a `claude` function or alias, the host calls the CLI directly on the first launch and leaves subsequent calls to the profile. A missing hook executable does not prevent PowerShell from starting.

PowerShell inherits its own session ID, hook port and token when hooks are available. **Any program run in that terminal can read its hook token and fake that terminal's status.** The token does not authenticate a client or authorize another terminal's hooks.

`SessionStart` attaches the conversation ID and existing working directory. A new ID resets transcript statistics. `SessionEnd` returns the shell to `running` but retains the last ID for resume. `ClaudeMonitor` checks the ConPTY job's process membership to report `claude`, `powershell` or `unknown` activity without reading terminal text. A transition from `claude` to `powershell` also clears a stale prompt if the end hook is missed. Direct launches without hooks only affect activity. Managed terminals ignore `SessionEnd` because `/clear` can also send it.

At startup, the host uses the file version only for an executable with product name `Claude Code`. Otherwise it runs `--version` with a two-second timeout. Claude Code 2.1.335 and newer get direct-exec hooks. Older or unknown versions get quoted shell commands without `PermissionRequest`, `PostToolUseFailure`, `StopFailure` or `Interrupt`. `SessionEnd` runs synchronously.

Each session keeps its terminal output in a bounded ring buffer. The `scrollbackBytes` setting defaults to 4 MiB. Offsets count bytes from the start of the session. The host does not persist terminal output. Claude Code's own conversation transcripts are separate.

- `SessionStart` sets running unless its source is `compact`. Prompt submission and tool start, success or failure set working. Background tools cannot clear waiting, and a tool start cannot clear approval.
- `PermissionRequest` or `permission_prompt` sets approval. Writing Enter or one choice from 1 to 9, optionally followed by Enter, sets working. A lone Escape sets waiting. Replayed input IDs are acknowledged without clearing a new prompt.
- `Stop`, `StopFailure`, `Interrupt`, `idle_prompt`, `elicitation_dialog` and `elicitation_url_dialog` set waiting.
- On exit, a requested close or interrupt sets stopped. Otherwise a zero exit code sets completed and a nonzero exit sets error.
- The host does not infer status from terminal text. It reads model and token usage from the transcript supplied by the hooks. It uses the latest reported assistant model and counts the latest usage per message ID. Missing metadata is omitted.

### Account and theme

`ClaudeAuth` runs outside the protocol loop and skips checks while no authenticated client is connected. It logs the resolved CLI path, not arguments or output. It retries `claude auth status --help` until successful, prefers JSON for supported checks and kills the process tree on a five-second timeout. It caches login state and method for 10 seconds. A client connecting after inactivity or a `claude` → `powershell` activity transition requests an early refresh. When the CLI cannot report status, Windows supplies only the size of `ANTHROPIC_API_KEY`, not its value. Clients get the current state after authentication and updates only on changes.

SQLite stores one shared theme object (up to 64 KiB of UTF-8 JSON). Any authenticated client can read it. The host checks write access, commits the replacement in a transaction, then notifies every other authenticated connection. No terminal lease is required.

### Discovery and restart

The host checks `~/.claude/sessions/<pid>.json` against live processes. External sessions own their consoles; DERMINAL can list them but cannot attach to them. The host finds saved conversations in `~/.claude/projects/*/*.jsonl` and refuses to resume an ID that is still live.

Disconnecting a client does not stop the terminal. Stopping the host does. On restart the host retains session metadata in SQLite and marks previously live sessions `disconnected`. Resuming a saved conversation starts a new process and replaces exited history entries after successful launch. An open shell with only a historical conversation ID neither hides the conversation from discovery nor blocks resume. The host reserves an ID requested for resume even before the first start hook.

## Networking and security

### Connections

Windows clients use `ws://127.0.0.1:<port>/v1` with the local token. The remote listener at `wss://<tailscale-ipv4>:47821/v1` binds only to the Tailscale adapter's IPv4 address in `100.64.0.0/10`, never to a wildcard address. The host checks the adapter every 15 seconds, rebinds when its address changes and removes the listener when there is no usable address.

Tailscale handles connectivity across Wi-Fi and cellular networks without port forwarding. The Windows host generates a self-signed ECDSA P-256 certificate for TLS. The phone pins its SHA-256 fingerprint during pairing. This certificate is separate from the Android release signing certificate.

### Pairing and authentication

The desktop requests a single-use, 128-bit base32 code valid for five minutes. The QR code contains the endpoint, host name, TLS fingerprint and pairing code. The first attempt consumes the code even if the desktop user denies the request.

The phone generates a 32-byte secret. The approval prompt receives the source IP observed by the host alongside the device’s self-reported name and platform. After local approval the host stores the secret under DPAPI and the phone saves its pairing in secure storage. On subsequent connections the host sends a fresh nonce and the phone authenticates with HMAC-SHA256. The host compares authentication codes in constant time.

Both listeners reject WebSocket upgrades carrying an `Origin` header with HTTP 403. The remote listener allows eight unauthenticated sockets per IP. Five wrong credentials from one remote IP in 60 seconds block that address for five minutes. Timeouts and disconnects do not count. Both limits return HTTP 429 and neither applies to the local listener.

### Access and audit

- Only one connection per terminal can send input or resize it. The creator initially controls the terminal. Writable clients can take over. Compare `controllerConnectionId` with `auth_ok.connectionId`, not the device ID: every desktop client uses `local`. Only paired remote controllers have a `controllerName` in snapshots and updates.
- With `control_denied`, the client correlates a refused takeover by both session ID and request UUID. Unrelated alerts leave pending keystrokes intact. The client sends them only after the same connection gains control, discards them on loss of the target, access or connection, and keeps a five-second timeout for older hosts.
- Read-only devices cannot take control. Revoking a device deletes its secret and closes its open connections.
- A remote create or resume needs a working directory in or under an approved folder. A resume must match the saved working directory. The approved list is not a filesystem sandbox.
- The SQLite audit log keeps the newest 10,000 events: pairing, authentication failures, connections, disconnections, device access and control changes, not terminal content. Failed sign-ins and denied pairings can fill at most 1,000 of those rows, so repeated attempts cannot push out the rest. Audit pages run newest first. The optional `before` cursor excludes that ID, and `more` appears only when older rows remain.

## Wire protocol v1

[PROTOCOL.md](PROTOCOL.md) defines the endpoints, authentication, message fields, errors and binary layout. JSON text messages carry control data. Binary messages carry terminal output with a session ID and absolute byte offset.

Every authenticated connection subscribes to session metadata until disconnect. `SessionManager` queues the initial snapshot and later `list` snapshots under the same lock as changes and removals. The socket's single writer encodes a snapshot one page at a time before sending later messages. Clients advertising `snapshot_pages` receive complete JSON messages below 2 MiB, with `more: true` until the last page. Legacy clients get one message, truncated with a logged warning when necessary.

The desktop restores tab order, active tab, split pane, orientation and divider position from local preferences only after the final snapshot page. Missing sessions are skipped.

Terminal output subscriptions are separate and end on removal. When a connection exceeds its 2 MiB send budget, the host resets the largest live backlogs first until the rest fit. After the ring wraps, a `reset` starts replay a quarter of the way into the retained bytes to leave room for incoming output. The host skips up to three UTF-8 continuation bytes and reports the resulting offset in `reset.from`. A positive `reset.from` marks the pane’s history as trimmed until replay restarts at zero. Each `input` message is limited to 64 KiB of UTF-8 data. Queued input refused after process exit returns `not_running`; a lost lease returns `not_controller`. The client replaces unpaired UTF-16 surrogates with U+FFFD before sending JSON.

The client retries transient failures with jittered exponential backoff capped at 30 seconds. After 60 seconds of stable connection the next retry starts at the initial delay. On reconnect the client resubscribes from its last offset. Input without an acknowledgment is unconfirmed and never automatically resent.

Session alerts come from live status changes, not snapshots. The client skips the focused session and locally muted sessions. Ready and waiting alerts share a 10-second cooldown per session; approval and exit alerts bypass and clear it. Windows uses in-app messages and, when the window is unfocused, native notifications where available. Native alerts do not include terminal content.

## Android

[Stay connected](../releases/REMOTE-ACCESS.md#stay-connected-on-android) is an Android-only opt-in, off by default. The non-exported `specialUse` foreground service supports the existing Flutter process. It does not open another socket, run a second Dart client or read credentials. It posts a silent, ongoing notification with private visibility and no session content. **Session notifications** is a separate opt-in for generic approval, input, completion and error alerts over a live connection. There is no push server.

- A new service start requires the app in the foreground, unlocked and online with a paired PC, with notifications and the **Stay connected** channel allowed. A saved opt-in waits for those conditions. A background network change alone cannot start it.
- An existing service can remain active during transient reconnects or biometric lock. The lock hides the workspace and blocks input and resize requests. Pairing data stays in `flutter_secure_storage`.
- Opting out, forgetting the host, receiving revocation or entering a blocked link state disables the preference. The service is non-sticky and stops with the task. Android can still stop the process; the service does not guarantee connectivity or notification delivery.

## Cost

DERMINAL needs no separate application server. Check Tailscale's current pricing and terms for the network you use.
