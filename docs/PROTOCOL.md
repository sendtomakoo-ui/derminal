# DERMINAL wire protocol v1

Clients exchange JSON text messages with the .NET host. Binary messages carry terminal output. JSON property names and `t` values are case-sensitive.

`uuid` means a non-nil UUID string in `8-4-4-4-12` form. `timestamp` means an ISO 8601 string with a UTC offset. Fields are required unless marked otherwise. A `?` marks an optional field. If an optional response field has no value, the host omits it rather than sending `null`.

The host negotiates WebSocket permessage-deflate when the client offers it. The host never compresses authentication or pairing responses.

## Endpoints and authentication

### Windows clients

Read `%LOCALAPPDATA%/DERMINAL/host.json`. It contains `{port: integer, token: string}` and no process ID. Base64-decode `token`. Unprotect the result with the Windows Data Protection API using `CurrentUser` and no optional entropy. Decode the result as UTF-8 to get the bearer token.

Connect to `ws://127.0.0.1:<port>/v1`. Send `local_auth` first. The local host does not send `hello`. Read the file again after a host restart.

### Remote clients

The host binds `wss://<Tailscale-IPv4>:47821/v1` only to an active Tailscale adapter's IPv4 address in `100.64.0.0/10`. It never binds to a wildcard or local network address. The host checks for address changes every 15 seconds. It removes the listener if the adapter has no usable IPv4 address.

Before sending credentials, pin the leaf certificate's SHA-256 fingerprint from the pairing URI. After `hello`, send `auth` or `pair_request` as the first client message.

For `auth`, use the device's raw 32-byte secret as the HMAC-SHA256 key. Authenticate the UTF-8 bytes of `derminal-auth-v1|<deviceId>|<nonce>`. Use the exact `deviceId` you send and the exact `nonce` you receive. Encode the 32-byte authentication code as uppercase or lowercase hex, or as standard base64.

The host replies to a failed handshake with `auth_fail`. After five failures from one IP address in 60 seconds, it blocks that address for five minutes. Blocked upgrades return HTTP 429.

### Local HTTP management

`GET /status` with `Authorization: Bearer <token>` returns `{version: string, running: true, sessions: integer}`. The session count includes only live sessions. `POST /shutdown` with the same authorization returns HTTP 204 and starts a graceful shutdown. The remote listener does not serve these routes.

The host also has a local POST route for hooks at `/hook/<sid>`. It uses a distinct bearer token for each session. It accepts `{event: string, payload: object}` and requires `payload.hook_event_name` to match `event`. This route is not a public client API.

## Messages from client to host

| `t` | Fields | Result and restrictions |
|---|---|---|
| `local_auth` | `token: string` | Send this first on loopback. The host replies with `auth_ok` or `auth_fail`. |
| `auth` | `deviceId: uuid`, `mac: string` | Send this first after a remote `hello`. The host replies with `auth_ok` or `auth_fail`. |
| `pair_request` | `code: string`, `deviceName: string` (1–128 chars, not blank), `platform: string` (1–32 chars), `secret: string` (base64 of exactly 32 bytes) | Send this first after a remote `hello`. The host consumes the code before it validates the request details. The pairing WebSocket closes after `pair_result`. Reconnect to authenticate. |
| `list` | — | The host replies with `sessions`. |
| `discover` | — | The host replies with `discovered`. |
| `subscribe` | `sid: uuid`, `from: u64` | Set `from` to the next byte the client needs. Use 0 for replay. The host sends terminal output in binary frames, with `reset` first if needed. |
| `unsubscribe` | `sid: uuid` | The host stops replay and streaming without a reply. |
| `input` | `sid: uuid`, `id: uuid`, `data: string` | Only the controller can send input. The limit is 65,536 UTF-8 bytes. The host replies with `ack` or `nack`. It remembers the most recent 4,096 successfully written input IDs per terminal and acknowledges a retained ID without writing the input again. Older IDs can be written again. Send Ctrl+C as `"\u0003"`. |
| `resize` | `sid: uuid`, `cols: integer`, `rows: integer` | Only the controller can resize. Both dimensions must be in the range 1–4096. On success the host broadcasts `session_update`. |
| `take_control` | `sid: uuid` | The client needs write access. On success the host broadcasts `session_update`. |
| `create` | `id: string` (1–128 chars), `cwd: string`, `title?: string` (≤256 chars), `group?: string` (≤128 chars) | The client needs write access. A remote `cwd` must be on the approved list. The host replies with `created` or a correlated `error`. |
| `resume` | `id: string` (1–128 chars), `claudeSessionId: uuid`, `cwd: string`, `title?: string`, `group?: string` | The client needs write access. The host refuses to resume a live ID. A remote `cwd` must be approved and match the conversation `cwd`. The host replies with `created` or a correlated `error`. |
| `rename` | `sid: uuid`, `value: string` (1–256 chars, not blank) | The client needs write access. The host broadcasts `session_update`. |
| `pin` | `sid: uuid`, `value: boolean` | The client needs write access. The host broadcasts `session_update`. |
| `set_group` | `sid: uuid`, `value: string` (≤128 chars; empty clears) | The client needs write access. The host broadcasts `session_update`. |
| `close` | `sid: uuid`, `force: boolean` | The client needs write access. With `force: false`, the host refuses to close a `working` or `approval` session. On removal it broadcasts `session_removed`. |
| `pair_offer` | — | Only local clients can request an offer. The host replies with `pair_offer` or `error`. |
| `pair_decide` | `requestId: uuid`, `approve: boolean`, `readOnly?: boolean` | Only local clients can decide a request. Include `readOnly` when approving. The host sends `pair_result` to the phone. |
| `devices` | — | Only local clients can request the `devices` reply. |
| `revoke` | `deviceId: uuid` | Only local clients can revoke a device. The host refreshes `devices`, sends `revoked` to each affected peer, and closes those connections. |
| `set_readonly` | `deviceId: uuid`, `value: boolean` | Only local clients can change this permission. The host refreshes `devices` and sends each affected peer an updated `auth_ok`. Setting the value to true releases those peers' control leases. |
| `settings_get` | — | Only local clients can request the `settings` reply. |
| `settings_set` | `approvedDirs?: string[]`, `scrollbackBytes?: integer`, `startup?: boolean` | Only local clients can change settings. The host sends `settings` to authenticated peers. Omitted keys keep their values. The approved list accepts at most 128 canonical paths to existing directories. Scrollback for new sessions has a range of 1–67,108,864 bytes and a default of 4,194,304. `startup` sets the Windows login startup entry. |
| `stop_host` | — | Only local clients can stop the host. The host shuts down gracefully and closes all sockets without an acknowledgment. |
| `audit` | `limit?: integer` | Only local clients can request the `audit` reply. The limit defaults to 100. The host clamps it to 1–500. |
| `ping` | `ts: any JSON value` | `pong` echoes `ts` unchanged. |

Set session `cwd` to a fully qualified Windows directory that exists. The path the client sends must be ≤4096 characters. For remote clients, the host resolves junctions and checks the normalized, canonical path against the approved list. Protocol write access does not grant Claude permissions or provide a filesystem sandbox.

If a request changes state and lists no success reply, its broadcast or error can be the only response.

## Messages from host to client

| `t` | Fields | Meaning |
|---|---|---|
| `hello` | `nonce: string`, `hostName: string`, `version: string` | Only remote clients receive this message. The host encodes 32 random bytes as 64 hex characters. Use that nonce string verbatim. |
| `auth_ok` | `deviceId: string`, `connectionId: uuid`, `readOnly: boolean`, `approvedDirs?: string[]` | `deviceId` is `local` or the paired device UUID. `connectionId` is unique to the WebSocket and changes on reconnect. Only remote authentication includes `approvedDirs`, which can be empty. An `auth_ok` after login updates the device's permission and keeps the same `connectionId`. |
| `auth_fail` | — | Authentication failed. The socket closes. |
| `sessions` | `items: SessionItem[]` | The host sends this in reply to `list`. |
| `session_update` | `item: SessionItem` | Add or replace the full session item, including control or status changes. The update can arrive before the corresponding `created`. |
| `session_removed` | `sid: uuid` | Remove the session. Its subscription ends too. |
| `discovered` | `live: LiveSession[]`, `resumable: ResumableSession[]` | The host lists the external processes and stored conversations it found. |
| `created` | `id: string`, `sid: uuid` | Match this reply to the `create` or `resume` request. |
| `reset` | `sid: uuid`, `from: u64` | Clear that terminal and set the next expected offset to `from` before reading the replay. A stale or invalid offset or a slow reader can cause a reset. |
| `ack` | `id: uuid` | The host accepted the input now or on an earlier request with that ID. |
| `nack` | `id: uuid`, `reason: string` | The host did not accept the input. |
| `pair_offer` | `uri: string`, `expiresAt: timestamp` | The URI is `derminal://pair?h=<IPv4>&p=47821&fp=<lowercase SHA-256 hex>&c=<base32 code>&n=<escaped hostname>`. The code has 128 bits and expires after five minutes. |
| `pair_pending` | `requestId: uuid`, `deviceName: string`, `platform: string` | Ask the local user to approve or deny the request. |
| `pair_closed` | `requestId: uuid` | The host notifies local clients when the user decides, the requester disconnects, or the request times out. Dismiss the matching prompt. |
| `pair_result` | `ok: boolean`, `deviceId?: uuid`, `readOnly?: boolean` | The host includes the optional fields only on success. The pairing socket closes after the reply. |
| `devices` | `items: DeviceItem[]` | Local clients receive the device list as a reply or an automatic update. |
| `settings` | `approvedDirs: string[]`, `scrollbackBytes?: integer`, `startup?: boolean`, `remoteAddress?: string` | The local snapshot always includes `scrollbackBytes` and `startup`. The host includes the bound Tailnet IPv4 address in `remoteAddress` and omits it when unavailable. It sends a local snapshot when the listener changes. Remote updates contain only `approvedDirs`. |
| `audit` | `items: AuditItem[]` | Only local clients receive audit items, newest first. |
| `pong` | `ts: any JSON value` | The host echoes `ping.ts`. |
| `error` | `reason: string`, `id?: string` | The host rejected the request. If present, `id` is a valid `create` or `resume` correlation ID. |
| `revoked` | — | The host removed the paired device. The socket closes. |

### Item shapes

- **SessionItem:** `sid: uuid`, `claudeSessionId: uuid`, `title: string`, `cwd: string`, `group: string`, `pinned: boolean`, `kind: "managed" | "resumed"`, `status: "starting" | "running" | "working" | "waiting" | "approval" | "completed" | "stopped" | "error" | "disconnected"`, `startedAt: timestamp`, `lastActivityAt: timestamp`, `exitCode?: i32`, `reason?: string`, `model?: string`, `usage?: {input: i64, output: i64, cacheRead: i64, cacheCreate: i64}`, `controller?: string`, `controllerConnectionId?: uuid`, `cols: integer`, `rows: integer`, `offset: u64`. The group can be empty. The `controller` value equals `deviceId`, either `local` or a UUID. Compare `controllerConnectionId` with your `auth_ok.connectionId` to tell which socket holds control. Both controller fields are omitted when unowned. `offset` is the absolute byte count, not the oldest offset in the ring buffer. The host omits the model or usage field if the transcript lacks that metadata.
- **LiveSession:** `pid: integer`, `sessionId: uuid`, `cwd: string`, `name?: string`, `status?: string`, `updatedAt?: timestamp`, `kind?: string`. Claude's process registry supplies `status` and `kind`. Neither field uses a DERMINAL enum. Clients cannot attach to these sessions.
- **ResumableSession:** `claudeSessionId: uuid`, `cwd: string`, `prompt: string`, `mtime: timestamp`. The prompt previews the first user prompt in up to 512 characters.
- **DeviceItem:** `deviceId: uuid`, `deviceName: string`, `platform: string`, `readOnly: boolean`, `createdAt: timestamp`, `lastSeenAt?: timestamp`. The host never sends the device secret.
- **AuditItem:** `id: i64`, `at: timestamp`, `event: string`, `deviceId?: string`, `sid?: uuid`, `ip?: string`. The event values are: `pair_offer`, `pair_approved`, `pair_denied`, `auth_failure`, `connect`, `disconnect`, `revoked`, `read_only_changed`, `control_taken`, `control_released`.

In `sessions.items[]` and `session_update.item`, `reason` is optional host-generated display text when the Claude process fails. It is not a protocol error code or part of the terminal stream. `exitCode` contains the process exit code when known. The host drains the PTY before reporting its final offset, but binary frames can arrive after the status update. The terminal output remains available for replay until the session is removed or the host restarts.

### Reasons

| Group | Strings |
|---|---|
| Input `nack` | `invalid_request`, `input_too_large`, `not_running`, `not_controller`, `input_busy` |
| Request / authorization | `invalid_request`, `local_only`, `read_only`, `unavailable`, `host_error` |
| Session | `unknown_session`, `invalid_cwd`, `cwd_not_approved`, `claude_not_found`, `hook_not_found`, `claude_launch_failed`, `cmd_requires_local_cwd`, `session_live`, `unknown_resume_cwd`, `resume_cwd_mismatch`, `not_running`, `not_controller`, `resize_failed`, `invalid_value`, `active` |
| Pairing / device | `tailnet_unavailable`, `invalid_pair_decision`, `unknown_device` |
| Settings | `invalid_approved_dirs`, `invalid_approved_dir`, `invalid_scrollback`, `invalid_startup` |

## Binary terminal output

Each binary WebSocket message uses the layout `01 | session UUID (16 bytes, RFC 4122 network order) | absolute offset (8 bytes, unsigned big-endian) | raw terminal bytes`. This example uses session `00112233-4455-6677-8899-aabbccddeeff`, offset 2, and bytes `ABC`:

```text
01 00 11 22 33 44 55 66 77 88 99 aa bb cc dd ee ff 00 00 00 00 00 00 00 02 41 42 43
```

Do not decode terminal output one frame at a time. UTF-8 characters and escape sequences can span messages. After attaching, subscribe at the next byte you expect. If the host sends a reset, use its offset in place of the one you tracked. Treat input without an acknowledgment as unconfirmed. Do not resend it automatically when you reconnect.
