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

The host replies to a failed handshake with `auth_fail`. After five failures from one remote IP address in 60 seconds, it blocks that address for five minutes. Blocked upgrades return HTTP 429. Only a wrong credential counts as a failure; a handshake that times out or disconnects does not. Loopback is never blocked. The host also returns HTTP 429 when one remote address already has 8 unauthenticated sockets open, and HTTP 403 for any upgrade that carries an `Origin` header, because only browsers send one.

### Capabilities and initial state

The remote `hello` and every `auth_ok` advertise `capabilities: ["powershell_claude", "session_activity", "claude_account", "snapshot_pages", "theme_sync", "control_denied", "powershell_resume", "audit_paging", "session_names"]`. Check the host list before using a feature. Treat a missing list as empty. Only pagination needs a client opt-in: include `"clientCapabilities":["snapshot_pages"]` in `local_auth` or `auth`. It does not change the HMAC input. Unknown capabilities are ignored.

The first `auth_ok` automatically subscribes the socket to session metadata. The host sends the complete `sessions` snapshot (possibly several messages), then the current `host_status`, then incremental changes. A permissions-only `auth_ok` does not repeat this sequence. `list` requests another ordered snapshot without resubscribing. A snapshot always precedes updates or removals made after it was captured. This subscription ends on disconnect and is independent of terminal `subscribe` and `unsubscribe`.

Each `sessions` message is a complete JSON object smaller than 2 MiB in UTF-8 before compression. With `snapshot_pages`, append `items` in order while `more` is true; replace the old list only after the final page, which omits `more`. No other messages interleave the pages. If an item alone exceeds the page limit, the host logs `session_item_truncated` and sends its ID and state with reduced metadata; stored metadata is unchanged. Without opt-in the host sends one message, logging `sessions_truncated` and omitting trailing items if necessary instead of disconnecting. Reconnect with pagination to retrieve the full list.

### Local HTTP management

`GET /status` with `Authorization: Bearer <token>` returns `{version: string, running: true, sessions: integer}`. The session count includes only live sessions. `POST /shutdown` with the same authorization returns HTTP 204 and starts a graceful shutdown. The remote listener does not serve these routes.

The host also has a local POST route for hooks at `/hook/<sid>`. It uses a distinct bearer token for each session. It accepts `{event: string, payload: object}` and requires `payload.hook_event_name` to match `event`. Every terminal kind uses it, including `powershell`. This route is not a public client API.

## Messages from client to host

The 512 KiB limit applies to the complete client JSON text message, including JSON escaping, not to each WebSocket fragment. The host rejects oversized or non-text messages before dispatch, so clients cannot rely on receiving a `nack` for rejected input.

| `t` | Fields | Result and restrictions |
|---|---|---|
| `local_auth` | `token: string`, `clientCapabilities?: string[]` | Send this first on loopback. The host replies with `auth_ok` or `auth_fail`. |
| `auth` | `deviceId: uuid`, `mac: string`, `clientCapabilities?: string[]` | Send this first after a remote `hello`. The host replies with `auth_ok` or `auth_fail`. |
| `pair_request` | `code: string`, `deviceName: string` (1–128 chars, not blank), `platform: string` (1–32 chars), `secret: string` (base64 of exactly 32 bytes) | Send this first after a remote `hello`. The host consumes the code before it validates the request details. The pairing WebSocket closes after `pair_result`. Reconnect to authenticate. |
| `list` | — | The host replies with one or more `sessions` messages. |
| `theme_get` | — | Any authenticated client can request `theme`. |
| `theme_set` | `json: object` | Requires write access, not a terminal lease. Limit: 65,536 UTF-8 bytes for the object as sent, including its braces, whitespace and escapes. After commit the host sends `theme` to all other authenticated clients, without a sender echo or acknowledgment. |
| `discover` | — | The host replies with `discovered`. |
| `subscribe` | `sid: uuid`, `from: u64` | Set `from` to the next byte the client needs. Use 0 for replay. The host sends terminal output in binary frames, with `reset` first if needed. |
| `unsubscribe` | `sid: uuid` | The host stops replay and streaming without a reply. |
| `input` | `sid: uuid`, `id: uuid`, `data: string` | Only the controller can send input. The host replies with `ack` or `nack`. Within the message limit, if decoded `data` exceeds 65,536 UTF-8 bytes, the host returns `nack` with reason `input_too_large`. It remembers the most recent 4,096 successfully written input IDs per terminal and acknowledges a retained ID without writing the input again. Older IDs can be written again. Send Ctrl+C as `"\u0003"`. |
| `resize` | `sid: uuid`, `cols: integer`, `rows: integer` | Only the controller can resize. Both dimensions must be in the range 1–4096. On success the host broadcasts `session_update`. |
| `take_control` | `sid: uuid`, `id?: uuid` | The client needs write access. On success the host broadcasts `session_update`. With `control_denied`, send a fresh request UUID when buffering input. A refusal returns a scoped `error` to the requester. Older hosts may return only a reason; use a timeout, not unrelated errors, to expire pending input. |
| `create` | `id: string` (1–128 chars), `cwd: string`, `title?: string` (≤256 chars), `group?: string` (≤128 chars) | The client needs write access. A remote `cwd` must be on the approved list. The host replies with `created` or a correlated `error`. |
| `create` | `mode: "powershellClaude"`, `id: string`, `title?: string`, `group?: string` | Same limits and write checks. Start Claude in persistent Windows PowerShell in the host user's home directory, which must be approved for remote callers. Omit `cwd`, `resume` and `claudeSessionId`. Combining them with this mode yields a correlated `invalid_request`. |
| `resume` | `id: string` (1–128 chars), `claudeSessionId: uuid`, `cwd: string`, `title?: string`, `group?: string` | The client needs write access. The host refuses to resume a live ID. A remote `cwd` must be approved and match the conversation `cwd`. The host replies with `created` or a correlated `error`. |
| `resume` | `mode: "powershellClaude"`, plus the `resume` fields above | Requires `powershell_resume`. Same checks as `resume`. Starts Windows PowerShell in `cwd` and resumes the conversation inside it, so the shell outlives Claude. The new session has kind `powershell`. Hosts without the capability return `invalid_request`. |
| `rename` | `sid: uuid`, `value: string` (1–256 chars, not blank), `scope?: "derminal" \| "temporary" \| "claude"` | The client needs write access. The host broadcasts `session_update`. `scope` requires `session_names`; without it the request only changes the DERMINAL name. See [Session names](#session-names). |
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
| `audit` | `limit?: integer`, `before?: i64` | Only local clients can request the `audit` reply. The limit defaults to 100. The host clamps it to 1–500. With `audit_paging`, `before` returns only items whose `id` is lower. |
| `ping` | `ts: any JSON value` | `pong` echoes `ts` unchanged. |

Set session `cwd` to a fully qualified Windows directory that exists. The path the client sends must be ≤4096 characters. For remote clients, the host resolves junctions and checks the normalized, canonical path against the approved list. Protocol write access does not grant Claude permissions or provide a filesystem sandbox.

If a request changes state and lists no success reply, its broadcast or error can be the only response.

## Messages from host to client

| `t` | Fields | Meaning |
|---|---|---|
| `hello` | `nonce: string`, `hostName: string`, `version: string`, `capabilities: string[]` | Only remote clients receive this message. The host encodes 32 random bytes as 64 hex characters. Use that nonce string verbatim. |
| `auth_ok` | `deviceId: string`, `connectionId: uuid`, `readOnly: boolean`, `approvedDirs?: string[]`, `capabilities: string[]` | `deviceId` is `local` or the paired device UUID. `connectionId` is unique to the WebSocket and changes on reconnect. Only remote authentication includes `approvedDirs`, which can be empty. An `auth_ok` after login updates the device's permission and keeps the same `connectionId`. |
| `auth_fail` | — | Authentication failed. The socket closes. |
| `sessions` | `items: SessionItem[]`, `more?: true` | Initial snapshot or `list` reply. `more` appears only on nonfinal pages for clients requesting `snapshot_pages`. |
| `host_status` | `claudeAccount: {state: "loggedIn" \| "loggedOut" \| "unknown", method: "account" \| "apiKey" \| null}` | Initial state after the snapshot, then only on changes. Describes the host CLI, not this device's authorization. |
| `theme` | `json: object \| null` | Shared, last committed theme; explicit `null` if none stored. Sent on `theme_get` and changes from other clients. |
| `session_update` | `item: SessionItem` | Add or replace the full session item, including control or status changes. The update can arrive before the corresponding `created`. |
| `session_removed` | `sid: uuid` | Remove the session. Its subscription ends too. |
| `discovered` | `live: LiveSession[]`, `resumable: ResumableSession[]` | The host lists the external processes and stored conversations it found. |
| `created` | `id: string`, `sid: uuid` | Match this reply to the `create` or `resume` request. |
| `reset` | `sid: uuid`, `from: u64` | Clear that terminal and set the next expected offset to `from` before reading the replay. A stale or invalid offset or a slow reader can cause a reset. A positive `from` means earlier bytes are no longer retained. A reset to zero starts a complete replay. |
| `ack` | `id: uuid` | The host accepted the input now or on an earlier request with that ID. |
| `nack` | `id: uuid`, `reason: string` | The host did not accept the input. |
| `pair_offer` | `uri: string`, `expiresAt: timestamp` | The URI is `derminal://pair?h=<IPv4>&p=47821&fp=<lowercase SHA-256 hex>&c=<base32 code>&n=<escaped hostname>`. The code has 128 bits and expires after five minutes. |
| `pair_pending` | `requestId: uuid`, `deviceName: string`, `platform: string`, `ip?: string` | Ask the local user to approve or deny the request. `ip` is the requester's address as the host saw it; the name and platform are only what the device claims. |
| `pair_closed` | `requestId: uuid` | The host notifies local clients when the user decides, the requester disconnects, or the request times out. Dismiss the matching prompt. |
| `pair_result` | `ok: boolean`, `deviceId?: uuid`, `readOnly?: boolean` | The host includes the optional fields only on success. The pairing socket closes after the reply. |
| `devices` | `items: DeviceItem[]` | Local clients receive the device list as a reply or an automatic update. |
| `settings` | `approvedDirs: string[]`, `scrollbackBytes?: integer`, `startup?: boolean`, `remoteAddress?: string` | The local snapshot always includes `scrollbackBytes` and `startup`. The host includes the bound Tailnet IPv4 address in `remoteAddress` and omits it when unavailable. It sends a local snapshot when the listener changes. Remote updates contain only `approvedDirs`. |
| `audit` | `items: AuditItem[]`, `before?: i64`, `more?: true` | Only local clients receive audit items, newest first. `before` echoes the request. `more` appears when older items remain. The host keeps the newest 10,000 items, of which at most 1,000 are `auth_failure` or `pair_denied`. |
| `pong` | `ts: any JSON value` | The host echoes `ping.ts`. |
| `error` | `reason: string`, `id?: string`, `code?: string`, `sid?: uuid` | The host rejected the request. `create` and `resume` errors echo a valid correlation ID. For a denied takeover, `code` is `control_denied`, `sid` is the affected session, and `id` echoes the request UUID if valid. Discard pending input only for a matching denial, never for an unrelated error. |
| `revoked` | — | The host removed the paired device. The socket closes. |

### Item shapes

- **SessionItem:** `sid: uuid`, `claudeSessionId: uuid | null`, `title: string`, `savedTitle?: string`, `cwd: string`, `group: string`, `pinned: boolean`, `kind: "managed" | "resumed" | "powershell"`, `activity: "claude" | "powershell" | "unknown"`, `status: "starting" | "running" | "working" | "waiting" | "approval" | "completed" | "stopped" | "error" | "disconnected"`, `startedAt: timestamp`, `lastActivityAt: timestamp`, `exitCode?: i32`, `reason?: string`, `model?: string`, `usage?: {input: i64, output: i64, cacheRead: i64, cacheCreate: i64}`, `controller?: string`, `controllerName?: string`, `controllerConnectionId?: uuid`, `cols: integer`, `rows: integer`, `offset: u64`. The group can be empty. The `controller` value equals `deviceId`, either `local` or a UUID. Compare `controllerConnectionId` with your `auth_ok.connectionId` to tell which socket holds control. `controllerName` is the paired device's name and is omitted for `local`. All controller fields are omitted when unowned. `offset` is the absolute byte count, not the oldest offset in the ring buffer. The host omits the model or usage field if the transcript lacks that metadata.
- **LiveSession:** `pid: integer`, `sessionId: uuid`, `cwd: string`, `name?: string`, `status?: string`, `updatedAt?: timestamp`, `kind?: string`. Claude's process registry supplies `status` and `kind`. Neither field uses a DERMINAL enum. Clients cannot attach to these sessions.
- **ResumableSession:** `claudeSessionId: uuid`, `cwd: string`, `prompt: string`, `mtime: timestamp`, `title?: string`. `title` is the conversation's name, up to 256 characters. A DERMINAL-only name replaces Claude's name. An "Everywhere" name fills in when Claude's own chosen name is out of reach. The prompt previews the first user prompt in up to 512 characters.
- **DeviceItem:** `deviceId: uuid`, `deviceName: string`, `platform: string`, `readOnly: boolean`, `createdAt: timestamp`, `lastSeenAt?: timestamp`. The host never sends the device secret.
- **AuditItem:** `id: i64`, `at: timestamp`, `event: string`, `deviceId?: string`, `sid?: uuid`, `ip?: string`. The event values are: `pair_offer`, `pair_approved`, `pair_denied`, `auth_failure`, `connect`, `disconnect`, `revoked`, `read_only_changed`, `control_taken`, `control_released`.

In `sessions.items[]` and `session_update.item`, `reason` is optional host-generated display text when the Claude process fails. It is not a protocol error code or part of the terminal stream. `exitCode` contains the process exit code when known. The host drains the PTY before reporting its final offset, but binary frames can arrive after the status update. The terminal output remains available for replay until the session is removed or the host restarts.

`kind` describes how the host launched a terminal; `activity` describes what is running now, independent of `status`. It can change from `unknown` to `claude` to `powershell` without ending. Unavailable activity is `unknown`.

A `powershell` terminal starts with `claudeSessionId: null`. When Claude starts in it through the host's `claude` function, the terminal takes that conversation's ID, `cwd`, model, usage and `working`, `waiting` or `approval` status. When Claude exits, `status` returns to `running` and the last `claudeSessionId` stays, so the conversation can be resumed later. A Claude started another way, such as by its full path, changes only `activity`.

`approval` means Claude is asking for permission. It clears when the answer is sent, a tool finishes, or the turn ends. `waiting` covers a finished, failed or interrupted turn.

`claudeAccount` can start as `unknown` while the host probes `claude auth status --help`. It keeps the first successful answer and retries a failed probe at the next check. Supported CLI status checks prefer JSON. Both commands have a five-second timeout. The host checks only while a client is connected. Results are cached for 10 seconds, with an early refresh when a PowerShell terminal returns from Claude. If unavailable, a nonempty `ANTHROPIC_API_KEY` indicates `loggedIn`/`apiKey`; otherwise the fallback is `unknown`/`null`. No account identifier, credential or command output is included.

### Session names

Hosts with `session_names` accept a `scope` on `rename`. Names are trimmed. A name with control characters returns `invalid_value`.

- **`derminal`:** Saves the name in DERMINAL. Claude keeps its own name for the conversation.
- **`temporary`:** Shows the name until the session ends or the host restarts. It is never saved. An empty `value` removes it. A session that has ended returns `not_running`.
- **`claude`:** Adds the name to the conversation's file in Claude, then saves it in DERMINAL. If that file is missing or cannot be written, the host returns `claude_name_unavailable` and changes nothing. A Claude window that already has the conversation open might keep its old name until the conversation is resumed.

While a temporary name shows, `title` holds it and `savedTitle` holds the saved name. Otherwise `savedTitle` is omitted. A `derminal` or `claude` rename also removes the temporary name.

### Examples

A paged client combines the following two `sessions` messages before applying changes. The example shows one item per page for readability.

```jsonl
{"t":"sessions","items":[{"sid":"00112233-4455-6677-8899-aabbccddeeff","claudeSessionId":null,"title":"Shell","cwd":"C:\\Users\\Example","group":"","pinned":false,"kind":"powershell","status":"running","startedAt":"2026-12-16T12:00:00Z","lastActivityAt":"2026-12-16T12:00:00Z","cols":120,"rows":30,"offset":0,"activity":"claude"}],"more":true}
{"t":"sessions","items":[{"sid":"11112233-4455-6677-8899-aabbccddeeff","claudeSessionId":null,"title":"Prompt","cwd":"C:\\Users\\Example","group":"","pinned":false,"kind":"powershell","status":"running","startedAt":"2026-12-16T11:00:00Z","lastActivityAt":"2026-12-16T11:00:00Z","cols":120,"rows":30,"offset":5,"activity":"powershell"}]}
{"t":"host_status","claudeAccount":{"state":"loggedIn","method":"account"}}
```

A launch request, an initial theme read and a write. Only the other authenticated sockets receive the final message.

```jsonl
{"t":"create","id":"shell-1","mode":"powershellClaude","title":"Shell"}
{"t":"theme_get"}
{"t":"theme","json":null}
{"t":"theme_set","json":{"accent":"#225588"}}
{"t":"theme","json":{"accent":"#225588"}}
```

### Reasons

| Group | Strings |
|---|---|
| Input `nack` | `invalid_request`, `input_too_large`, `not_running`, `not_controller`, `input_busy` |
| Request / authorization | `invalid_request`, `local_only`, `read_only`, `unavailable`, `host_error` |
| Session | `unknown_session`, `invalid_cwd`, `cwd_not_approved`, `claude_not_found`, `hook_not_found`, `claude_launch_failed`, `cmd_requires_local_cwd`, `session_live`, `unknown_resume_cwd`, `resume_cwd_mismatch`, `not_running`, `not_controller`, `resize_failed`, `invalid_value`, `claude_name_unavailable`, `active` |
| Pairing / device | `tailnet_unavailable`, `invalid_pair_decision`, `unknown_device` |
| Settings | `invalid_approved_dirs`, `invalid_approved_dir`, `invalid_scrollback`, `invalid_startup` |
| Theme | `invalid_request` (missing, non-object or invalid Unicode), `theme_too_large`, `read_only` |

## Binary terminal output

Each binary WebSocket message uses the layout `01 | session UUID (16 bytes, RFC 4122 network order) | absolute offset (8 bytes, unsigned big-endian) | raw terminal bytes`. This example uses session `00112233-4455-6677-8899-aabbccddeeff`, offset 2, and bytes `ABC`:

```text
01 00 11 22 33 44 55 66 77 88 99 aa bb cc dd ee ff 00 00 00 00 00 00 00 02 41 42 43
```

Do not decode terminal output one frame at a time. UTF-8 characters and escape sequences can span messages. After attaching, subscribe at the next byte you expect. If the host sends a reset, use its offset in place of the one you tracked. Treat input without an acknowledgment as unconfirmed. Do not resend it automatically when you reconnect.
