using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;

namespace Derminal.Host;

internal sealed class SessionManager
{
    private readonly object _gate = new();
    private readonly Dictionary<Guid, SessionItem> _items;
    private readonly Dictionary<Guid, Terminal> _terminals = [];
    private readonly HostStore _store;
    private readonly HostLog _log;
    private readonly ClaudeDiscovery _discovery;
    private readonly string _hookExe = Path.Combine(AppContext.BaseDirectory, "derminal-hook.exe");
    private readonly (string Executable, string CommandLine)? _terminalCommand;
    private int _hookPort;
    private bool _stopping;

    public SessionManager(HostStore store, HostLog log, (string Executable, string CommandLine)? terminalCommand = null)
    {
        _store = store;
        _log = log;
        _terminalCommand = terminalCommand;
        _discovery = new(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude"));
        _items = store.Sessions().ToDictionary(static item => item.Sid);
        foreach (var item in _items.Values.ToArray())
        {
            if (HookStatus.IsLive(item.Status))
            {
                _items[item.Sid] = item with { Status = "disconnected", Controller = null, Offset = 0 };
                _store.Save(_items[item.Sid]);
            }
        }
    }

    public event Action<SessionItem>? Changed;
    public event Action<Guid>? Removed;
    public event Action<Guid>? OutputReady;

    public void StartHooks(int port)
    {
        _hookPort = port;
        HostFiles.SaveAtomic(HostFiles.HooksFile, ClaudeCommand.HookSettings(_hookExe));
    }

    public SessionItem[] List()
    {
        lock (_gate)
        {
            return _items.Values.Select(WithTerminalState).OrderByDescending(static item => item.Pinned)
                .ThenByDescending(static item => item.LastActivityAt).ToArray();
        }
    }

    public (LiveSession[] Live, ResumableSession[] Resumable) Discover()
    {
        var managed = List().Where(static item => HookStatus.IsLive(item.Status)).Select(static item => item.ClaudeSessionId).ToHashSet();
        var live = _discovery.Live().Where(item => !managed.Contains(item.SessionId)).ToArray();
        return (live, _discovery.Resumable());
    }

    public bool TryGetRing(Guid sid, out ByteRing? ring)
    {
        lock (_gate)
        {
            ring = _terminals.GetValueOrDefault(sid)?.Output;
            return _items.ContainsKey(sid);
        }
    }

    public (Guid Sid, string? Error) Create(ClientIdentity client, string cwd, Guid? resume, string? title, string? group)
    {
        if (!client.CanWrite)
        {
            return (default, "read_only");
        }

        string? directory = ApprovedDirectory.Resolve(cwd);
        if (directory is null)
        {
            return (default, "invalid_cwd");
        }

        string? executable = _terminalCommand?.Executable ?? ClaudeCommand.Find();
        if (executable is null)
        {
            return (default, "claude_not_found");
        }

        if (_terminalCommand is null && !File.Exists(_hookExe))
        {
            return (default, "hook_not_found");
        }

        lock (_gate)
        {
            if (_stopping || !client.CanWrite)
            {
                return (default, "unavailable");
            }

            var settings = _store.Settings();
            if (!client.Local && !settings.ApprovedDirs.Any(approved => ApprovedDirectory.Contains(approved, directory)))
            {
                return (default, "cwd_not_approved");
            }

            SessionItem? previous = null;
            if (resume is Guid existing)
            {
                if (_items.Values.Any(item => item.ClaudeSessionId == existing && HookStatus.IsLive(item.Status)) ||
                    _discovery.IsSessionLive(existing))
                {
                    return (default, "session_live");
                }

                previous = _items.Values.Where(item => item.ClaudeSessionId == existing).MaxBy(static item => item.LastActivityAt);
                if (!client.Local)
                {
                    string? known = ApprovedDirectory.Resolve(previous?.Cwd ?? _discovery.Find(existing)?.Cwd);
                    if (known is null)
                    {
                        return (default, "unknown_resume_cwd");
                    }

                    if (!string.Equals(directory, known, StringComparison.OrdinalIgnoreCase))
                    {
                        return (default, "resume_cwd_mismatch");
                    }
                }
            }

            if (executable.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) && directory.StartsWith(@"\\", StringComparison.Ordinal))
            {
                return (default, "cmd_requires_local_cwd");
            }

            Guid sid = Guid.NewGuid();
            Guid claudeId = resume ?? Guid.NewGuid();
            var now = DateTimeOffset.UtcNow;
            string fallbackTitle = Path.GetFileName(directory);
            var item = new SessionItem(sid, claudeId, title ?? previous?.Title ?? (fallbackTitle.Length > 0 ? fallbackTitle : directory),
                directory, group ?? previous?.Group ?? string.Empty, previous?.Pinned ?? false, resume is null ? "managed" : "resumed",
                "starting", now, now, null, null, null, client.DeviceId, previous?.Cols ?? 120, previous?.Rows ?? 30, 0);
            var terminal = new Terminal(settings.ScrollbackBytes);
            terminal.Control.TryTake(client.ConnectionId, readOnly: false);

            try
            {
                var command = _terminalCommand ?? ClaudeCommand.Arguments(executable, claudeId, resume is not null, HostFiles.HooksFile);
                _store.Save(item);
                terminal.Pty = ConPty.Start(command.Executable, command.CommandLine, directory,
                    ClaudeCommand.EnvironmentBlock(sid, _hookPort, terminal.HookToken), (short)item.Cols, (short)item.Rows,
                    (bytes, length) =>
                    {
                        terminal.Output.Append(bytes.AsSpan(0, length));
                        OutputReady?.Invoke(sid);
                    });
            }
            catch (Exception ex) when (ex is Win32Exception or IOException or UnauthorizedAccessException or COMException or InvalidOperationException)
            {
                _store.Remove(sid);
                CryptographicOperations.ZeroMemory(terminal.HookToken);
                _log.Write("claude_launch_failed", ex);
                return (default, "claude_launch_failed");
            }

            _items.Add(sid, item);
            _terminals.Add(sid, terminal);
            _store.Audit("control_taken", client.DeviceId, sid, client.Ip);
            Changed?.Invoke(WithTerminalState(item));
            if (previous?.Status == "disconnected")
            {
                Remove(previous.Sid);
            }

            terminal.Watch = ObserveExitAsync(sid, terminal);
            return (sid, null);
        }
    }

    public bool HookAllowed(Guid sid, string? token)
    {
        lock (_gate)
        {
            return _terminals.TryGetValue(sid, out var terminal) && HostAuth.VerifyToken(terminal.HookToken, token);
        }
    }

    public void Hook(Guid sid, string @event, JsonElement payload)
    {
        lock (_gate)
        {
            if (!_terminals.TryGetValue(sid, out var terminal) || !_items.TryGetValue(sid, out var item) ||
                !HookStatus.IsLive(item.Status) || _stopping || terminal.Closing || terminal.Pty.Exited.IsCompleted ||
                !payload.Uuid("session_id", out Guid claudeId) || (@event != "SessionStart" && claudeId != item.ClaudeSessionId))
            {
                return;
            }

            if (claudeId != item.ClaudeSessionId)
            {
                // Claude's in-terminal /clear command can begin a new conversation on the same PTY.
                terminal.Transcript = null;
                item = item with { ClaudeSessionId = claudeId, Model = null, Usage = null };
            }

            string? transcript = ApprovedDirectory.Normalize(payload.Text("transcript_path"));
            if (transcript is not null && string.Equals(Path.GetFileName(transcript), $"{claudeId:D}.jsonl", StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(terminal.Transcript?.Path, transcript, StringComparison.OrdinalIgnoreCase))
            {
                terminal.Transcript = new(transcript);
            }

            string? status = HookStatus.Map(@event, payload.Text("notification_type"));
            if (status is not null)
            {
                Save(item with { Status = status, LastActivityAt = DateTimeOffset.UtcNow });
            }
        }
    }

    public async Task<string?> InputAsync(ClientIdentity client, Guid sid, Guid id, byte[] data)
    {
        Task<string?> pending;
        lock (_gate)
        {
            if (!_terminals.TryGetValue(sid, out var terminal) || terminal.Closing || terminal.Pty.Exited.IsCompleted ||
                !HookStatus.IsLive(_items[sid].Status))
            {
                return "not_running";
            }

            if (!Allowed())
            {
                return "not_controller";
            }

            pending = terminal.Pty.WriteAsync(id, data, Allowed);

            bool Allowed()
            {
                lock (_gate)
                {
                    return !_stopping && !terminal.Closing && !terminal.Pty.Exited.IsCompleted &&
                        client.Active && terminal.Control.Allows(client.ConnectionId, client.ReadOnly);
                }
            }
        }

        return await pending.ConfigureAwait(false);
    }

    public string? Resize(ClientIdentity client, Guid sid, short cols, short rows)
    {
        lock (_gate)
        {
            if (!_terminals.TryGetValue(sid, out var terminal) || terminal.Closing || terminal.Pty.Exited.IsCompleted ||
                !HookStatus.IsLive(_items[sid].Status))
            {
                return "not_running";
            }

            if (!client.Active || !terminal.Control.Allows(client.ConnectionId, client.ReadOnly))
            {
                return "not_controller";
            }

            if (!terminal.Pty.Resize(cols, rows))
            {
                return "resize_failed";
            }

            Save(_items[sid] with { Cols = cols, Rows = rows });
            return null;
        }
    }

    public string? TakeControl(ClientIdentity client, Guid sid)
    {
        lock (_gate)
        {
            if (!_terminals.TryGetValue(sid, out var terminal) || terminal.Closing || terminal.Pty.Exited.IsCompleted ||
                !HookStatus.IsLive(_items[sid].Status))
            {
                return "not_running";
            }

            if (!client.Active || !terminal.Control.TryTake(client.ConnectionId, client.ReadOnly))
            {
                return "read_only";
            }

            _store.Audit("control_taken", client.DeviceId, sid, client.Ip);
            Save(_items[sid] with { Controller = client.DeviceId });
            return null;
        }
    }

    public void Release(ClientIdentity client)
    {
        lock (_gate)
        {
            foreach (var (sid, terminal) in _terminals)
            {
                if (terminal.Control.Release(client.ConnectionId))
                {
                    _store.Audit("control_released", client.DeviceId, sid, client.Ip);
                    Save(_items[sid] with { Controller = null });
                }
            }
        }
    }

    public string? SetMetadata(ClientIdentity client, Guid sid, string action, JsonElement value)
    {
        lock (_gate)
        {
            if (!client.CanWrite)
            {
                return "read_only";
            }

            if (!_items.TryGetValue(sid, out var item))
            {
                return "unknown_session";
            }

            SessionItem? updated = action switch
            {
                "rename" when value.StringValue() is { Length: > 0 and <= 256 } title && !string.IsNullOrWhiteSpace(title) => item with { Title = title },
                "set_group" when value.StringValue() is { Length: <= 128 } group => item with { Group = group },
                "pin" when value.ValueKind is JsonValueKind.True or JsonValueKind.False => item with { Pinned = value.GetBoolean() },
                _ => null,
            };
            if (updated is null)
            {
                return "invalid_value";
            }

            Save(updated);
            return null;
        }
    }

    public async Task<string?> CloseAsync(ClientIdentity client, Guid sid, bool force)
    {
        Terminal? terminal;
        lock (_gate)
        {
            if (!client.CanWrite)
            {
                return "read_only";
            }

            if (!_items.TryGetValue(sid, out var item))
            {
                return "unknown_session";
            }

            if (!force && item.Status is "working" or "approval")
            {
                return "active";
            }

            if (!_terminals.TryGetValue(sid, out terminal))
            {
                Remove(sid);
                return null;
            }

            terminal.Closing = true;
        }

        await DisposeAsync(terminal.Pty).ConfigureAwait(false);
        await terminal.Watch.ConfigureAwait(false);
        lock (_gate)
        {
            Remove(sid);
        }

        return null;
    }

    public void RefreshTranscripts()
    {
        KeyValuePair<Guid, Terminal>[] relevant;
        lock (_gate)
        {
            relevant = _terminals.Where(pair => pair.Value.Transcript is not null && HookStatus.IsLive(_items[pair.Key].Status)).ToArray();
        }

        foreach (var (sid, terminal) in relevant)
        {
            if (terminal.Transcript is { } transcript)
            {
                Refresh(sid, transcript);
            }
        }
    }

    public async Task StopAsync()
    {
        Terminal[] terminals;
        lock (_gate)
        {
            _stopping = true;
            terminals = _terminals.Values.ToArray();
            foreach (var item in _items.Values.ToArray())
            {
                if (HookStatus.IsLive(item.Status))
                {
                    Save(item with { Status = "disconnected", Controller = null, LastActivityAt = DateTimeOffset.UtcNow });
                }
            }
        }

        await Task.WhenAll(terminals.Select(async terminal =>
        {
            await DisposeAsync(terminal.Pty).ConfigureAwait(false);
            await terminal.Watch.ConfigureAwait(false);
        })).ConfigureAwait(false);
    }

    private async Task ObserveExitAsync(Guid sid, Terminal terminal)
    {
        int? code = null;
        try
        {
            code = await terminal.Pty.Exited.ConfigureAwait(false);
        }
        catch (Win32Exception ex)
        {
            _log.Write("process_wait_failed", ex);
        }

        var endedAt = DateTimeOffset.UtcNow;
        // The pseudoconsole can emit more bytes after the process exits. Drain it before reporting the final offset.
        await DisposeAsync(terminal.Pty).ConfigureAwait(false);
        lock (_gate)
        {
            if (_items.TryGetValue(sid, out var item) && !_stopping)
            {
                if (item.Controller is not null && terminal.Control.Owner is Guid oldOwner)
                {
                    terminal.Control.Release(oldOwner);
                    _store.Audit("control_released", item.Controller, sid, null);
                }

                string status = HookStatus.Exit(code ?? -1, terminal.Closing);
                string? reason = status != "error" ? null
                    : code is null ? "The host could not read the Claude Code exit status."
                    : terminal.Output.Range.End == 0 ? "Claude Code exited without writing terminal output."
                    : "Claude Code exited unexpectedly. Check the terminal output for details.";
                Save(item with
                {
                    Status = status,
                    Controller = null,
                    ExitCode = code,
                    Reason = reason,
                    LastActivityAt = endedAt
                });
            }
        }

        if (terminal.Transcript is { } transcript)
        {
            Refresh(sid, transcript);
        }
    }

    private async Task DisposeAsync(ConPty pty)
    {
        try
        {
            await pty.DisposeAsync().ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is TimeoutException or Win32Exception or IOException)
        {
            _log.Write("process_teardown_failed", ex);
        }
    }

    private void Refresh(Guid sid, TranscriptFile transcript)
    {
        lock (transcript)
        {
            var (model, usage) = transcript.Refresh();
            lock (_gate)
            {
                if (_items.TryGetValue(sid, out var item) && _terminals.TryGetValue(sid, out var terminal) &&
                    terminal.Transcript == transcript && (item.Model != model || item.Usage != usage))
                {
                    Save(item with { Model = model, Usage = usage });
                }
            }
        }
    }

    private SessionItem WithTerminalState(SessionItem item) => _terminals.TryGetValue(item.Sid, out var terminal)
        ? item with { Offset = terminal.Output.Range.End, ControllerConnectionId = item.Controller is null ? null : terminal.Control.Owner }
        : item;

    private void Save(SessionItem item)
    {
        _store.Save(item);
        _items[item.Sid] = item;
        Changed?.Invoke(WithTerminalState(item));
    }

    private void Remove(Guid sid)
    {
        if (_items.Remove(sid))
        {
            _store.Remove(sid);
            if (_terminals.Remove(sid, out var terminal))
            {
                CryptographicOperations.ZeroMemory(terminal.HookToken);
            }

            Removed?.Invoke(sid);
        }
    }

    private sealed class Terminal(int capacity)
    {
        public ConPty Pty { get; set; } = null!;
        public Task Watch { get; set; } = Task.CompletedTask;
        public ByteRing Output { get; } = new(capacity);
        public ControlLease Control { get; } = new();
        public byte[] HookToken { get; } = HostAuth.NewToken();
        public TranscriptFile? Transcript { get; set; }
        public bool Closing { get; set; }
    }
}

internal sealed class ClientIdentity(Guid connectionId, string deviceId, bool local, bool readOnly, string ip)
{
    public Guid ConnectionId { get; } = connectionId;
    public string DeviceId { get; } = deviceId;
    public bool Local { get; } = local;
    public string Ip { get; } = ip;
    private volatile bool _active = true;
    private volatile bool _readOnly = readOnly;
    public bool Active { get => _active; set => _active = value; }
    public bool ReadOnly { get => _readOnly; set => _readOnly = value; }
    public bool CanWrite => Active && !ReadOnly;
}
