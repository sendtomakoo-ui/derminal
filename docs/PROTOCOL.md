# DERMINAL wire protocol v1

This is the client-facing reference for the .NET host. JSON property names and `t` values are case-sensitive. `uuid` means a non-nil UUID string in `8-4-4-4-12` form. `timestamp` is an ISO 8601 string with a UTC offset. An optional response field (`?`) is omitted when unavailable, not serialized as `null`. Unless specified, a field is required. Text messages are JSON; binary messages are terminal output. WebSocket permessage-deflate is negotiated when the client offers it; authentication and pairing responses are not compressed.

## Endpoints and authentication

- Windows: read `%LOCALAPPDATA%/DERMINAL/host.json`, `{port: integer, token: string}` (no PID). Base64-decode `token`, unprotect with Windows DPAPI `CurrentUser` and no optional entropy, then decode as UTF-8 to obtain the bearer token. Connect to `ws://127.0.0.1:<port>/v1`. Send `local_auth` first; there is no local `hello`. Re-read the file after a host restart.
- Remote: `wss://<Tailscale-IPv4>:47821/v1`, bound only to an active Tailscale adapter's IPv4 in `100.64.0.0/10`, never to a wildcard or LAN address. The host checks for changes every 15 seconds and removes the listener if the adapter has no usable IPv4. Pin the leaf certificate's SHA-256 fingerprint from the pairing URI before sending credentials. After `hello`, send `auth` or `pair_request` as the first client message. For `auth`, calculate HMAC-SHA256 with the device's raw 32-byte secret over UTF-8 `derminal-auth-v1|<deviceId>|<nonce>`, using the exact `deviceId` sent on the wire and the exact `nonce` received. Encode the 32-byte MAC as hex (either case) or standard base64. A failed handshake gets `auth_fail`; five failures in 60 seconds block that IP for five minutes (HTTP 429 at the upgrade).
- Local HTTP management: `GET /status` with `Authorization: Bearer <token>` returns `{version: string, running: true, sessions: integer}` (live session count). `POST /shutdown` with the same authorization returns HTTP 204 and initiates graceful shutdown. These routes are not available on the remote listener. The local per-session hook POST route `/hook/<sid>` additionally uses a distinct per-session bearer token and accepts `{event: string, payload: object}` with `payload.hook_event_name` matching `event`; it is not a public client API.

## Client → host

| `t` | Fields | Result / restrictions |
|---|---|---|
| `local_auth` | `token: string` | Loopback first message; `auth_ok` or `auth_fail`. |
| `auth` | `deviceId: uuid`, `mac: string` | Remote first message after `hello`; `auth_ok` or `auth_fail`. |
| `pair_request` | `code: string`, `deviceName: string` (1–128 chars, not blank), `platform: string` (1–32 chars), `secret: string` (base64 of exactly 32 bytes) | Remote first message after `hello`. The code is consumed before validating request details. The pairing WebSocket closes after `pair_result`; reconnect to authenticate. |
| `list` | — | `sessions`. |
| `discover` | — | `discovered`. |
| `subscribe` | `sid: uuid`, `from: u64` | `from` is the next needed byte, 0 for replay. Terminal binary frames; `reset` first if needed. |
| `unsubscribe` | `sid: uuid` | Stops replay and streaming; no reply. |
| `input` | `sid: uuid`, `id: uuid`, `data: string` | Max 65,536 UTF-8 bytes. Controller only. `ack` or `nack`; duplicate accepted IDs are acknowledged without writing again. Send Ctrl+C as `"\u0003"`. |
| `resize` | `sid: uuid`, `cols: integer`, `rows: integer` | Controller only; bounds 1–4096. Success broadcasts `session_update`. |
| `take_control` | `sid: uuid` | Writable clients only; success broadcasts `session_update`. |
| `create` | `id: string` (1–128 chars), `cwd: string`, `title?: string` (≤256 chars), `group?: string` (≤128 chars) | `created` or correlated `error`. Writable only; remote cwd must be approved. |
| `resume` | `id: string` (1–128 chars), `claudeSessionId: uuid`, `cwd: string`, `title?: string`, `group?: string` | `created` or correlated `error`. Writable only. Refused if the ID is live. Remote cwd must be approved and match the conversation cwd. |
| `rename` | `sid: uuid`, `value: string` (1–256 chars, not blank) | Writable only; broadcasts `session_update`. |
| `pin` | `sid: uuid`, `value: boolean` | Writable only; broadcasts `session_update`. |
| `set_group` | `sid: uuid`, `value: string` (≤128 chars; empty clears) | Writable only; broadcasts `session_update`. |
| `close` | `sid: uuid`, `force: boolean` | Writable only. With `force: false`, refuses `working` or `approval`; successful removal broadcasts `session_removed`. |
| `pair_offer` | — | Local only; response `pair_offer` or `error`. |
| `pair_decide` | `requestId: uuid`, `approve: boolean`, `readOnly?: boolean` | Local only; `readOnly` required when approving. Sends `pair_result` to the phone. |
| `devices` | — | Local only; `devices`. |
| `revoke` | `deviceId: uuid` | Local only; refreshes `devices`, sends `revoked` to the affected peer(s), and closes those connections. |
| `set_readonly` | `deviceId: uuid`, `value: boolean` | Local only; refreshes `devices` and sends the affected peer(s) updated `auth_ok`. Setting true releases their control leases. |
| `settings_get` | — | Local only; `settings`. |
| `settings_set` | `approvedDirs?: string[]`, `scrollbackBytes?: integer`, `startup?: boolean` | Local only; pushes `settings` to authenticated peers. Omitted keys retain their values. At most 128 canonical, existing approved directories; scrollback 1–67,108,864 bytes for new sessions (default 4,194,304). `startup` sets the Windows login startup entry. |
| `stop_host` | — | Local only; gracefully stops the host and closes all sockets. No acknowledgment. |
| `audit` | `limit?: integer` | Local only; `audit`. Defaults to 100; clamped to 1–500. |
| `ping` | `ts: any JSON value` | `pong` echoes `ts` unchanged. |

Session `cwd` must be a fully-qualified, existing Windows directory (client input ≤4096 chars). Remote allowlisting checks normalized/canonical paths, including junction resolution. Write access via the protocol is not a Claude permission or filesystem sandbox. Mutating requests not explicitly listing a success reply may produce only their associated broadcast or error.

## Host → client

| `t` | Fields | Meaning |
|---|---|---|
| `hello` | `nonce: string`, `hostName: string`, `version: string` | Remote only. The nonce is 32 random bytes encoded as 64 hex characters; use that string verbatim. |
| `auth_ok` | `deviceId: string`, `readOnly: boolean`, `approvedDirs?: string[]` | `deviceId` is `local` or the paired device UUID. `approvedDirs` is present on remote auth only (possibly empty). An `auth_ok` after login updates the device permission. |
| `auth_fail` | — | Authentication failure; socket closes. |
| `sessions` | `items: SessionItem[]` | `list` response. |
| `session_update` | `item: SessionItem` | Full session upsert, including control or status updates. May arrive before the corresponding `created`. |
| `session_removed` | `sid: uuid` | Remove session; subscription is removed too. |
| `discovered` | `live: LiveSession[]`, `resumable: ResumableSession[]` | Discovered external processes and stored conversations. |
| `created` | `id: string`, `sid: uuid` | Correlates to `create` or `resume`. |
| `reset` | `sid: uuid`, `from: u64` | Clear that terminal, set the next expected offset to `from`, then consume replay. May follow stale/invalid offsets or slow consumption. |
| `ack` | `id: uuid` | Input accepted (or previously accepted with that ID). |
| `nack` | `id: uuid`, `reason: string` | The input was not accepted. |
| `pair_offer` | `uri: string`, `expiresAt: timestamp` | The URI is `derminal://pair?h=<IPv4>&p=47821&fp=<lowercase SHA-256 hex>&c=<base32 code>&n=<escaped hostname>`. Code has 128 bits and a five-minute lifetime. |
| `pair_pending` | `requestId: uuid`, `deviceName: string`, `platform: string` | Request for a local user's decision. |
| `pair_closed` | `requestId: uuid` | Local broadcast when the request is decided, disconnects, or times out. Dismiss any corresponding prompt. |
| `pair_result` | `ok: boolean`, `deviceId?: uuid`, `readOnly?: boolean` | The optional fields are present only on success; the pairing socket then closes. |
| `devices` | `items: DeviceItem[]` | Local response or automatic update. |
| `settings` | `approvedDirs: string[]`, `scrollbackBytes?: integer`, `startup?: boolean`, `remoteAddress?: string` | Local snapshot always has `scrollbackBytes` and `startup`; `remoteAddress` is the currently bound Tailnet IPv4 and is omitted when unavailable. Sent locally on listener changes. Remote settings pushes contain only `approvedDirs`. |
| `audit` | `items: AuditItem[]` | Local only; newest first. |
| `pong` | `ts: any JSON value` | Echo of `ping.ts`. |
| `error` | `reason: string`, `id?: string` | Request rejected. `id` is only a valid `create` or `resume` correlation ID. |
| `revoked` | — | The paired device was removed; socket closes. |

### Item shapes

- **SessionItem:** `sid: uuid`, `claudeSessionId: uuid`, `title: string`, `cwd: string`, `group: string` (can be empty), `pinned: boolean`, `kind: "managed" | "resumed"`, `status: "starting" | "running" | "working" | "waiting" | "approval" | "completed" | "stopped" | "error" | "disconnected"`, `startedAt: timestamp`, `lastActivityAt: timestamp`, `exitCode?: i32`, `model?: string`, `usage?: {input: i64, output: i64, cacheRead: i64, cacheCreate: i64}`, `controller?: string`, `cols: integer`, `rows: integer`, `offset: u64`. `controller` equals `deviceId` (`local` or UUID), although control belongs to one socket, not every socket using that ID. `offset` is the absolute byte count, not the ring's oldest offset. Model and usage are omitted if no corresponding transcript metadata exists.
- **LiveSession:** `pid: integer`, `sessionId: uuid`, `cwd: string`, `name?: string`, `status?: string`, `updatedAt?: timestamp`, `kind?: string`. `status` and `kind` come from Claude's own process registry and are not DERMINAL enums. These sessions cannot be attached.
- **ResumableSession:** `claudeSessionId: uuid`, `cwd: string`, `prompt: string` (first user prompt preview, up to 512 chars), `mtime: timestamp`.
- **DeviceItem:** `deviceId: uuid`, `deviceName: string`, `platform: string`, `readOnly: boolean`, `createdAt: timestamp`, `lastSeenAt?: timestamp`. No device secret is transmitted by the host.
- **AuditItem:** `id: i64`, `at: timestamp`, `event: string`, `deviceId?: string`, `sid?: uuid`, `ip?: string`. Events: `pair_offer`, `pair_approved`, `pair_denied`, `auth_failure`, `connect`, `disconnect`, `revoked`, `read_only_changed`, `control_taken`, `control_released`.

### Reasons

| Group | Strings |
|---|---|
| Input `nack` | `invalid_request`, `input_too_large`, `not_running`, `not_controller`, `input_busy` |
| Request / authorization | `invalid_request`, `local_only`, `read_only`, `unavailable`, `host_error` |
| Session | `unknown_session`, `invalid_cwd`, `cwd_not_approved`, `claude_not_found`, `hook_not_found`, `claude_launch_failed`, `cmd_requires_local_cwd`, `session_live`, `unknown_resume_cwd`, `resume_cwd_mismatch`, `not_running`, `not_controller`, `resize_failed`, `invalid_value`, `active` |
| Pairing / device | `tailnet_unavailable`, `invalid_pair_decision`, `unknown_device` |
| Settings | `invalid_approved_dirs`, `invalid_approved_dir`, `invalid_scrollback`, `invalid_startup` |

## Binary terminal output

Each binary WebSocket message is `01 | session UUID (16 bytes, RFC 4122 network order) | absolute offset (8 bytes, unsigned big-endian) | raw terminal bytes`. Example: session `00112233-4455-6677-8899-aabbccddeeff`, offset 2, bytes `ABC`:

```text
01 00 11 22 33 44 55 66 77 88 99 aa bb cc dd ee ff 00 00 00 00 00 00 00 02 41 42 43
```

Do not decode terminal output per frame: UTF-8 characters and escape sequences may span messages. After attaching, subscribe at the next expected byte; a reset supersedes the previously tracked offset. Unacknowledged input is unconfirmed; do not auto-resend it on reconnect.
