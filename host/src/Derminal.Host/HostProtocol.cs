using System.Collections.Concurrent;
using System.Net;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Derminal.Host;

internal sealed class HostProtocol
{
    private static readonly string[] Capabilities = ["powershell_claude", "session_activity", "claude_account", "snapshot_pages", "theme_sync", "control_denied", "powershell_resume", "audit_paging", "session_names"];
    private readonly HostStore _store;
    private readonly SessionManager _sessions;
    private readonly HostLog _log;
    private readonly byte[] _localToken;
    private readonly string _fingerprint;
    private readonly Action _shutdown;
    private readonly TimeProvider _clock;
    private readonly object _security = new();
    private readonly ConcurrentDictionary<Guid, WireConnection> _clients = new();
    private readonly Dictionary<Guid, PendingPair> _pending = [];
    private readonly PairingCodes _codes = new();
    private readonly AuthFailures _failures = new();
    private IPEndPoint? _remoteEndpoint;
    private ClaudeAccount _account = ClaudeAccount.Unknown;

    public HostProtocol(HostStore store, SessionManager sessions, HostLog log, byte[] localToken, string fingerprint,
        Action shutdown, TimeProvider? clock = null)
    {
        _store = store;
        _sessions = sessions;
        _log = log;
        _localToken = localToken;
        _fingerprint = fingerprint;
        _shutdown = shutdown;
        _clock = clock ?? TimeProvider.System;
        sessions.OutputReady += sid =>
        {
            foreach (var client in _clients.Values)
            {
                client.Signal(sid);
            }
        };
    }

    public bool HasAuthenticatedClients() => _clients.Values.Any(static client => client.Identity is { Active: true });

    public void UpdateAccount(ClaudeAccount account)
    {
        lock (_security)
        {
            if (_account != account)
            {
                _account = account;
                Broadcast(HostStatus());
            }
        }
    }

    private object HostStatus() => new { t = "host_status", claudeAccount = _account };

    public void UpdateAddress(IPEndPoint? endpoint)
    {
        lock (_security)
        {
            if (!Equals(_remoteEndpoint, endpoint))
            {
                _codes.Clear();
                _remoteEndpoint = endpoint;
                Broadcast(LocalSettings(_store.Settings()), localOnly: true);
            }
        }
    }

    public bool Blocked(IPAddress ip) => _failures.Blocked(ip, _clock.GetUtcNow());

    public void RequestShutdown() => _shutdown();

    public void CloseAll()
    {
        foreach (var client in _clients.Values)
        {
            client.End();
        }
    }

    public async Task ServeAsync(WebSocket socket, IPAddress ip, bool local, Action authenticated, CancellationToken cancellation)
    {
        await using var client = new WireConnection(socket, ip, local, cancellation);
        if (!_clients.TryAdd(client.Id, client))
        {
            return;
        }

        IDisposable? metadata = null;
        try
        {
            string? nonce = local ? null : Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
            if (!local)
            {
                client.Send(new { t = "hello", nonce, hostName = Environment.MachineName, version = Program.Version, capabilities = Capabilities }, sensitive: true);
            }

            using var handshake = CancellationTokenSource.CreateLinkedTokenSource(client.Cancellation);
            handshake.CancelAfter(TimeSpan.FromSeconds(10));
            JsonDocument? first;
            try
            {
                first = await client.ReadAsync(handshake.Token).ConfigureAwait(false);
            }
            catch (JsonException)
            {
                client.End(new { t = "auth_fail" });
                return;
            }

            using (first)
            {
                if (first is null)
                {
                    return;
                }

                if (!local && first.RootElement.Text("t") == "pair_request")
                {
                    await PairAsync(client, first.RootElement).ConfigureAwait(false);
                    return;
                }

                metadata = Authenticate(client, first.RootElement, nonce, authenticated);
                if (metadata is null)
                {
                    return;
                }
            }

            while (client.Identity is { Active: true } && !client.Cancellation.IsCancellationRequested)
            {
                using var message = await client.ReadAsync(client.Cancellation).ConfigureAwait(false);
                if (message is null)
                {
                    break;
                }

                await DispatchAsync(client, message.RootElement).ConfigureAwait(false);
            }
        }
        catch (Exception ex) when (ex is OperationCanceledException or IOException or WebSocketException or JsonException)
        {
            // The peer disconnected, or sent a malformed frame.
        }
        catch (Exception ex) when (ex is SqliteException or CryptographicException or UnauthorizedAccessException)
        {
            _log.Write("request_failed", ex);
            client.End(new { t = "error", reason = "host_error" });
        }
        finally
        {
            metadata?.Dispose();
            _clients.TryRemove(client.Id, out _);
            if (client.Identity is { } identity)
            {
                identity.Active = false;
                _sessions.Release(identity);
                _store.Audit("disconnect", identity.DeviceId, null, identity.Ip);
            }
        }
    }

    private IDisposable? Authenticate(WireConnection client, JsonElement message, string? nonce, Action authenticated)
    {
        lock (_security)
        {
            if (!client.Local && Blocked(client.Ip))
            {
                client.End(new { t = "auth_fail" });
                return null;
            }

            string? id = null;
            bool readOnly = false;
            string? token = client.Local && message.Text("t") == "local_auth" ? message.Text("token") : null;
            string? suppliedMac = !client.Local && message.Text("t") == "auth" ? message.Text("mac") : null;
            if (token is not null && HostAuth.VerifyToken(_localToken, token))
            {
                id = "local";
            }
            else if (suppliedMac is not null && message.Uuid("deviceId", out Guid deviceId) &&
                HostAuth.Decode32(suppliedMac, allowHex: true) is { } mac && _store.LoadDevice(deviceId) is { } device)
            {
                try
                {
                    if (HostAuth.VerifyDevice(device.Secret, message.Text("deviceId")!, nonce!, mac))
                    {
                        id = deviceId.ToString("D");
                        readOnly = device.ReadOnly;
                        _store.Seen(deviceId);
                    }
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(device.Secret);
                }
            }

            if (id is null)
            {
                if (suppliedMac is not null)
                {
                    _failures.Fail(client.Ip, _clock.GetUtcNow());
                }

                if (token is not null || suppliedMac is not null)
                {
                    _store.Audit("auth_failure", null, null, client.Ip.ToString());
                }

                client.End(new { t = "auth_fail" });
                return null;
            }

            authenticated();
            client.SnapshotPages = message.Field("clientCapabilities") is { ValueKind: JsonValueKind.Array } features &&
                features.EnumerateArray().Any(static feature => feature.StringValue() == "snapshot_pages");
            SendAuth(client, id, readOnly);
            var identity = new ClientIdentity(client.Id, id, client.Local, readOnly, client.Ip.ToString());
            client.Identity = identity;
            _store.Audit("connect", id, null, identity.Ip);
            return _sessions.Subscribe(items =>
            {
                client.SendSnapshot(items, _log);
                client.Send(HostStatus());
            }, item => client.Send(new { t = "session_update", item = WireJson.ForWire(item) }), sid =>
            {
                client.Unsubscribe(sid);
                client.Send(new { t = "session_removed", sid });
            });
        }
    }

    private async Task PairAsync(WireConnection client, JsonElement message)
    {
        Guid requestId = Guid.NewGuid();
        PendingPair request;
        lock (_security)
        {
            string? code = message.Text("code");
            bool validCode = !Blocked(client.Ip) && _codes.Burn(code, _clock.GetUtcNow());
            if (!validCode || message.Text("deviceName") is not { Length: > 0 and <= 128 } name || string.IsNullOrWhiteSpace(name) ||
                message.Text("platform") is not { Length: > 0 and <= 32 } platform ||
                HostAuth.Decode32(message.Text("secret")) is not { } secret)
            {
                if (code is not null)
                {
                    if (!validCode)
                    {
                        _failures.Fail(client.Ip, _clock.GetUtcNow());
                    }

                    _store.Audit("pair_denied", null, null, client.Ip.ToString());
                }

                client.End(new { t = "pair_result", ok = false });
                return;
            }

            request = new(client.Ip.ToString(), name, platform, secret);
            _pending.Add(requestId, request);
            Broadcast(new { t = "pair_pending", requestId, deviceName = name, platform, ip = request.Ip }, localOnly: true);
        }

        try
        {
            using var timer = CancellationTokenSource.CreateLinkedTokenSource(client.Cancellation);
            timer.CancelAfter(TimeSpan.FromMinutes(5));
            var disconnected = client.ReadAsync(timer.Token);
            if (await Task.WhenAny(request.Decision.Task, disconnected).ConfigureAwait(false) == request.Decision.Task)
            {
                var result = await request.Decision.Task.ConfigureAwait(false);
                client.End(result is DeviceItem paired
                    ? new { t = "pair_result", ok = true, deviceId = paired.DeviceId, readOnly = paired.ReadOnly }
                    : new { t = "pair_result", ok = false });
            }

            try
            {
                using var ignored = await disconnected.ConfigureAwait(false);
            }
            catch (Exception ex) when (ex is OperationCanceledException or WebSocketException or IOException or JsonException)
            {
                // The pairing socket closes after the result or on timeout.
            }
        }
        finally
        {
            lock (_security)
            {
                if (_pending.Remove(requestId))
                {
                    _store.Audit("pair_denied", null, null, request.Ip);
                    Broadcast(new { t = "pair_closed", requestId }, localOnly: true);
                }

                CryptographicOperations.ZeroMemory(request.Secret);
            }
        }
    }

    private async Task DispatchAsync(WireConnection client, JsonElement message)
    {
        if (client.Identity is not { Active: true } identity)
        {
            return;
        }

        string? type = message.Text("t");
        if (type is "pair_offer" or "pair_decide" or "devices" or "revoke" or "set_readonly" or "settings_get" or "settings_set" or "audit" or "stop_host" && !identity.Local)
        {
            Error(client, "local_only");
            return;
        }

        Guid sid = message.Uuid("sid", out Guid id) ? id : Guid.Empty;
        switch (type)
        {
            case "list":
                _sessions.SendSnapshot(items => client.SendSnapshot(items, _log));
                break;
            case "theme_get":
                lock (_security)
                {
                    client.Send(new { t = "theme", json = _store.Theme() });
                }

                break;
            case "theme_set":
                SetTheme(client, identity, message.Field("json"));
                break;
            case "discover":
                var (live, resumable) = _sessions.Discover();
                client.Send(new { t = "discovered", live, resumable });
                break;
            case "subscribe" when (sid != Guid.Empty && message.Field("from") is { ValueKind: JsonValueKind.Number } position && position.TryGetUInt64(out ulong from)):
                if (_sessions.TryGetRing(sid, out var buffer))
                {
                    client.Subscribe(sid, buffer, from);
                }
                else
                {
                    Error(client, "unknown_session");
                }

                break;
            case "unsubscribe" when sid != Guid.Empty:
                client.Unsubscribe(sid);
                break;
            case "input" when message.Uuid("id", out Guid inputId):
                string? data = message.Text("data");
                var failure = sid == Guid.Empty || data is null ? "invalid_request" : Encoding.UTF8.GetByteCount(data) > 64 * 1024
                    ? "input_too_large" : await _sessions.InputAsync(identity, sid, inputId, Encoding.UTF8.GetBytes(data)).WaitAsync(client.Cancellation).ConfigureAwait(false);
                client.Send(new { t = failure is null ? "ack" : "nack", id = inputId, reason = failure });
                break;
            case "resize" when sid != Guid.Empty && message.Integer("cols", out int cols) && message.Integer("rows", out int rows) &&
                cols is > 0 and <= 4096 && rows is > 0 and <= 4096:
                MaybeError(client, _sessions.Resize(identity, sid, (short)cols, (short)rows));
                break;
            case "take_control" when sid != Guid.Empty:
                if (_sessions.TakeControl(identity, sid) is { } denial)
                {
                    client.Send(new
                    {
                        t = "error", code = "control_denied", sid, reason = denial,
                        id = message.Uuid("id", out Guid takeoverId) ? takeoverId : (Guid?)null
                    });
                }

                break;
            case "create" or "resume":
                Launch(client, identity, type, message);
                break;
            case "rename" when sid != Guid.Empty && message.Field("scope").ValueKind != JsonValueKind.Undefined:
                MaybeError(client, _sessions.Rename(identity, sid, message.Text("value"), message.Text("scope")));
                break;
            case "rename" or "pin" or "set_group" when sid != Guid.Empty:
                MaybeError(client, _sessions.SetMetadata(identity, sid, type, message.Field("value")));
                break;
            case "close" when sid != Guid.Empty && message.Boolean("force", out bool force):
                _ = CloseSessionAsync(client, identity, sid, force);
                break;
            case "pair_offer":
                Offer(client);
                break;
            case "pair_decide" when message.Uuid("requestId", out Guid requestId) && message.Boolean("approve", out bool approve):
                if ((!message.Boolean("readOnly", out bool readOnly) && approve) || !Decide(requestId, approve, readOnly))
                {
                    Error(client, "invalid_pair_decision");
                }

                break;
            case "devices":
                client.Send(new { t = "devices", items = _store.Devices() });
                break;
            case "revoke" when message.Uuid("deviceId", out Guid revoked):
                ChangeDevice(client, revoked, null);
                break;
            case "set_readonly" when message.Uuid("deviceId", out Guid device) && message.Boolean("value", out bool value):
                ChangeDevice(client, device, value);
                break;
            case "settings_get":
                lock (_security)
                {
                    client.Send(LocalSettings(_store.Settings()));
                }

                break;
            case "settings_set":
                Settings(client, message);
                break;
            case "stop_host":
                RequestShutdown();
                break;
            case "audit":
                int limit = message.Integer("limit", out int requested) ? Math.Clamp(requested, 1, 500) : 100;
                var cursor = message.Field("before");
                long? before = cursor.ValueKind == JsonValueKind.Number && cursor.TryGetInt64(out long beforeId) ? beforeId : null;
                if (cursor.ValueKind != JsonValueKind.Undefined && before is null)
                {
                    Error(client, "invalid_request");
                    break;
                }

                var items = _store.AuditLog(limit + 1, before);
                bool? more = items.Length > limit ? true : null;
                client.Send(new { t = "audit", items = items.Take(limit), before, more });
                break;
            case "ping" when message.Field("ts").ValueKind != JsonValueKind.Undefined:
                client.Send(new { t = "pong", ts = message.Field("ts") });
                break;
            default:
                Error(client, "invalid_request");
                break;
        }
    }

    private async Task CloseSessionAsync(WireConnection client, ClientIdentity identity, Guid sid, bool force)
    {
        try
        {
            MaybeError(client, await _sessions.CloseAsync(identity, sid, force).ConfigureAwait(false));
        }
        catch (Exception ex)
        {
            // This task outlives dispatch and sometimes the socket. Observe failures here.
            _log.Write("session_close_failed", ex);
            Error(client, "host_error");
        }
    }

    private void Launch(WireConnection client, ClientIdentity identity, string type, JsonElement message)
    {
        string? requestId = message.Text("id");
        if (requestId is not { Length: > 0 and <= 128 })
        {
            Error(client, "invalid_request");
            return;
        }

        string? title = message.Text("title");
        string? group = message.Text("group");
        if (title is { Length: > 256 } || group is { Length: > 128 })
        {
            Error(client, "invalid_request", requestId);
            return;
        }

        Guid sid;
        string? error;
        bool powerShell = message.Field("mode").ValueKind != JsonValueKind.Undefined;
        if (powerShell && (message.Text("mode") != "powershellClaude" || message.Field("resume").ValueKind != JsonValueKind.Undefined))
        {
            Error(client, "invalid_request", requestId);
            return;
        }

        if (powerShell && type == "create")
        {
            if (message.Field("cwd").ValueKind != JsonValueKind.Undefined ||
                message.Field("claudeSessionId").ValueKind != JsonValueKind.Undefined)
            {
                Error(client, "invalid_request", requestId);
                return;
            }

            (sid, error) = _sessions.CreatePowerShellClaude(identity, title, group);
        }
        else
        {
            Guid resume = Guid.Empty;
            if (message.Text("cwd") is not { Length: > 0 and <= 4096 } cwd || (type == "resume" && !message.Uuid("claudeSessionId", out resume)))
            {
                Error(client, "invalid_request", requestId);
                return;
            }

            (sid, error) = _sessions.Create(identity, cwd, resume == Guid.Empty ? null : resume, title, group, powerShell);
        }

        if (error is not null)
        {
            Error(client, error, requestId);
        }
        else
        {
            client.Send(new { t = "created", id = requestId, sid });
        }
    }

    private void Offer(WireConnection client)
    {
        lock (_security)
        {
            if (_remoteEndpoint is not { } endpoint)
            {
                Error(client, "tailnet_unavailable");
                return;
            }

            var (code, expiresAt) = _codes.Issue(_clock.GetUtcNow());
            string uri = $"derminal://pair?h={endpoint.Address}&p={endpoint.Port}&fp={_fingerprint}&c={code}&n={Uri.EscapeDataString(Environment.MachineName)}";
            _store.Audit("pair_offer", "local", null, client.Ip.ToString());
            client.Send(new { t = "pair_offer", uri, expiresAt }, sensitive: true);
        }
    }

    private bool Decide(Guid requestId, bool approve, bool readOnly)
    {
        lock (_security)
        {
            if (!_pending.TryGetValue(requestId, out var request))
            {
                return false;
            }

            DeviceItem? device = null;
            if (approve)
            {
                device = new(Guid.NewGuid(), request.Name, request.Platform, readOnly, _clock.GetUtcNow(), null);
                _store.AddDevice(device, request.Secret);
            }

            _pending.Remove(requestId);
            request.Decision.TrySetResult(device);
            _store.Audit(approve ? "pair_approved" : "pair_denied", device?.DeviceId.ToString("D"), null, request.Ip);
            Broadcast(new { t = "pair_closed", requestId }, localOnly: true);
            if (approve)
            {
                Broadcast(new { t = "devices", items = _store.Devices() }, localOnly: true);
            }

            return true;
        }
    }

    private void ChangeDevice(WireConnection requester, Guid deviceId, bool? readOnly)
    {
        lock (_security)
        {
            if (!(readOnly is bool value ? _store.SetReadOnly(deviceId, value) : _store.Revoke(deviceId)))
            {
                Error(requester, "unknown_device");
                return;
            }

            string id = deviceId.ToString("D");
            foreach (var client in _clients.Values)
            {
                if (client.Identity is not { } identity || identity.DeviceId != id)
                {
                    continue;
                }

                if (readOnly is bool updated)
                {
                    identity.ReadOnly = updated;
                    if (updated)
                    {
                        _sessions.Release(identity);
                    }

                    SendAuth(client, id, updated);
                }
                else
                {
                    identity.Active = false;
                    client.End(new { t = "revoked" });
                    _sessions.Release(identity);
                }
            }

            _store.Audit(readOnly is null ? "revoked" : "read_only_changed", id, null, requester.Ip.ToString());
            Broadcast(new { t = "devices", items = _store.Devices() }, localOnly: true);
        }
    }

    private void SetTheme(WireConnection client, ClientIdentity identity, JsonElement json)
    {
        lock (_security)
        {
            if (!identity.CanWrite)
            {
                Error(client, "read_only");
                return;
            }

            if (json.ValueKind != JsonValueKind.Object)
            {
                Error(client, "invalid_request");
                return;
            }

            string raw;
            try
            {
                raw = json.GetRawText();
                if (Encoding.UTF8.GetByteCount(raw) > 64 * 1024)
                {
                    Error(client, "theme_too_large");
                    return;
                }

                // JsonDocument defers decoding escapes. Reject unpaired surrogates before committing.
                var reader = new Utf8JsonReader(Encoding.UTF8.GetBytes(raw));
                while (reader.Read())
                {
                    if (reader.TokenType is JsonTokenType.PropertyName or JsonTokenType.String)
                    {
                        _ = reader.GetString();
                    }
                }
            }
            catch (InvalidOperationException)
            {
                Error(client, "invalid_request");
                return;
            }

            _store.SaveTheme(raw);
            Broadcast(new { t = "theme", json }, except: client);
        }
    }

    private void Settings(WireConnection client, JsonElement message)
    {
        lock (_security)
        {
            var options = _store.Settings();
            if (message.Field("approvedDirs") is { ValueKind: not JsonValueKind.Undefined } dirs)
            {
                if (dirs.ValueKind != JsonValueKind.Array || dirs.GetArrayLength() > 128)
                {
                    Error(client, "invalid_approved_dirs");
                    return;
                }

                var approved = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var path in dirs.EnumerateArray())
                {
                    if (path.StringValue() is not { Length: > 0 and <= 4096 } raw || ApprovedDirectory.Resolve(raw) is not { } directory)
                    {
                        Error(client, "invalid_approved_dir");
                        return;
                    }

                    approved.Add(directory);
                }

                options = options with { ApprovedDirs = approved.ToArray() };
            }

            if (message.Field("scrollbackBytes").ValueKind != JsonValueKind.Undefined)
            {
                if (!message.Integer("scrollbackBytes", out int bytes) || bytes is <= 0 or > 64 * 1024 * 1024)
                {
                    Error(client, "invalid_scrollback");
                    return;
                }

                options = options with { ScrollbackBytes = bytes };
            }

            if (message.Field("startup").ValueKind != JsonValueKind.Undefined)
            {
                if (!message.Boolean("startup", out bool startup))
                {
                    Error(client, "invalid_startup");
                    return;
                }

                HostFiles.SetStartup(startup);
                options = options with { Startup = startup };
            }

            _store.Save(options);
            Broadcast(LocalSettings(options), localOnly: true);
            foreach (var remote in _clients.Values)
            {
                if (remote.Identity is { Active: true, Local: false })
                {
                    remote.Send(new { t = "settings", options.ApprovedDirs });
                }
            }
        }
    }

    private void Broadcast(object message, bool localOnly = false, WireConnection? except = null)
    {
        foreach (var client in _clients.Values)
        {
            if (client != except && client.Identity is { Active: true } identity && (!localOnly || identity.Local))
            {
                client.Send(message);
            }
        }
    }

    private void SendAuth(WireConnection client, string deviceId, bool readOnly) => client.Send(new
    {
        t = "auth_ok",
        deviceId,
        connectionId = client.Id,
        readOnly,
        capabilities = Capabilities,
        approvedDirs = client.Local ? null : _store.Settings().ApprovedDirs,
    }, sensitive: true);

    private object LocalSettings(HostSettings settings) => new
    {
        t = "settings",
        settings.ApprovedDirs,
        settings.ScrollbackBytes,
        settings.Startup,
        remoteAddress = _remoteEndpoint?.Address.ToString(),
    };

    private static void MaybeError(WireConnection client, string? error)
    {
        if (error is not null)
        {
            Error(client, error);
        }
    }

    private static void Error(WireConnection client, string reason, string? id = null) => client.Send(new { t = "error", reason, id });

    private sealed record PendingPair(string Ip, string Name, string Platform, byte[] Secret)
    {
        public TaskCompletionSource<DeviceItem?> Decision { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }
}
