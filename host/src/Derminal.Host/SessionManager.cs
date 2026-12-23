using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;

namespace Derminal.Host;

internal sealed class SessionManager
{
    private readonly object _gate = new();
    // Held around _gate, never inside it, so two renames cannot leave Claude and DERMINAL with different names.
    private readonly object _claudeRename = new();
    private readonly Dictionary<Guid, SessionItem> _items;
    private readonly Dictionary<Guid, Terminal> _terminals = [];
    private readonly HostStore _store;
    private readonly HostLog _log;
    private readonly ClaudeDiscovery _discovery;
    private readonly string _hookExe = Path.Combine(AppContext.BaseDirectory, "derminal-hook.exe");
    private readonly (string Executable, string CommandLine)? _terminalCommand;
    private int _hookPort;
    private bool _stopping;

    public SessionManager(HostStore store, HostLog log, (string Executable, string CommandLine)? terminalCommand = null,
        ClaudeDiscovery? discovery = null)
    {
        _store = store;
        _log = log;
        _terminalCommand = terminalCommand;
        _discovery = discovery ?? new(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude"), log);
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

    public async Task StartHooksAsync(int port, ClaudeAuth cli, CancellationToken cancellation)
    {
        _hookPort = port;
        if (File.Exists(_hookExe))
        {
            var version = await cli.VersionAsync(cancellation).ConfigureAwait(false);
            HostFiles.SaveAtomic(HostFiles.HooksFile, ClaudeCommand.HookSettings(_hookExe, version));
        }
    }

    public SessionItem[] List()
    {
        lock (_gate)
        {
            return _items.Values.Select(WithTerminalState).OrderByDescending(static item => item.Pinned)
                .ThenByDescending(static item => item.LastActivityAt).ToArray();
        }
    }

    // Callbacks only enqueue frames. Keep the enqueue, not just the copy, ordered with Save and Remove.
    public void SendSnapshot(Action<SessionItem[]> enqueue)
    {
        lock (_gate)
        {
            enqueue(List());
        }
    }

    public IDisposable Subscribe(Action<SessionItem[]> snapshot, Action<SessionItem> changed, Action<Guid> removed)
    {
        lock (_gate)
        {
            snapshot(List());
            Changed += changed;
            Removed += removed;
            return new Subscription(this, changed, removed);
        }
    }

    public (LiveSession[] Live, ResumableSession[] Resumable) Discover()
    {
        Guid[] managed;
        ConPty[] shells;
        lock (_gate)
        {
            managed = _terminals.Values.Where(static terminal => !terminal.Pty.Exited.IsCompleted)
                .Select(static terminal => terminal.ActiveClaudeId).OfType<Guid>().ToArray();
            shells = _terminals.Where(pair => _items[pair.Key].Kind == "powershell" && !pair.Value.Pty.Exited.IsCompleted)
                .Select(static pair => pair.Value.Pty).ToArray();
        }

        // Check job membership now, even if discovery races the monitor's first poll or a relaunch.
        var (live, resumable) = _discovery.Discover(managed, process => shells.Any(shell => shell.Contains(process)));
        var names = _store.Names();
        return (live, resumable.Select(item => Named(item, names)).ToArray());
    }

    // A DERMINAL-only name always wins. A name shared with Claude only fills in once Claude's own is out of reach.
    private static string? ChosenName((string? Title, bool Local) stored, ResumableSession? found) =>
        stored.Local || found is not { Chosen: true } ? stored.Title : found.Title;

    private static ResumableSession Named(ResumableSession item, Dictionary<Guid, (string Title, bool Local)> names) =>
        item with { Title = ChosenName(names.GetValueOrDefault(item.ClaudeSessionId), item) ?? item.Title };

    public bool TryGetRing(Guid sid, out ByteRing? ring)
    {
        lock (_gate)
        {
            ring = _terminals.GetValueOrDefault(sid)?.Output;
            return _items.ContainsKey(sid);
        }
    }

    public (Guid Sid, string? Error) CreatePowerShellClaude(ClientIdentity client, string? title, string? group) =>
        Create(client, Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), null, title, group, powerShell: true);

    public (Guid Sid, string? Error) Create(ClientIdentity client, string cwd, Guid? resume, string? title, string? group, bool powerShell = false)
    {
        if (!client.CanWrite)
        {
            return (default, "read_only");
        }

        // Resolve opens the directory (including UNC shares). Authorize the path first, then
        // check the final target under the lock in case of junctions or a settings change.
        if (!client.Local && !_store.Settings().ApprovedDirs.Any(approved => ApprovedDirectory.Contains(approved, cwd)))
        {
            return (default, "cwd_not_approved");
        }

        string? directory = ApprovedDirectory.Resolve(cwd);
        if (directory is null)
        {
            return (default, "invalid_cwd");
        }

        var command = _terminalCommand;
        string? cli = command?.Executable ?? ClaudeCommand.Find();
        bool hooks = command is not null || File.Exists(_hookExe);
        if (powerShell)
        {
            command ??= ClaudeCommand.PowerShellArguments(cli, hooks ? HostFiles.HooksFile : null, resume);
        }

        string? executable = command?.Executable ?? cli;
        if (executable is null)
        {
            return (default, "claude_not_found");
        }

        if (!powerShell && !hooks)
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
                if (_terminals.Values.Any(terminal => terminal.ActiveClaudeId == existing && !terminal.Pty.Exited.IsCompleted) ||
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

            // cmd.exe leaves a network folder for C:\Windows, where Claude cannot find the conversation.
            if ((!powerShell || resume is not null) && ClaudeCommand.IsScript(cli) && directory.StartsWith(@"\\", StringComparison.Ordinal))
            {
                return (default, "cmd_requires_local_cwd");
            }

            Guid sid = Guid.NewGuid();
            Guid? claudeId = powerShell ? null : resume ?? Guid.NewGuid();
            var now = DateTimeOffset.UtcNow;
            string fallbackTitle = Path.GetFileName(directory);
            string kind = powerShell ? "powershell" : resume is null ? "managed" : "resumed";
            bool? titleLocal = title is not null ? true : null;
            if (title is null && resume is Guid saved)
            {
                var stored = _store.Names().GetValueOrDefault(saved);
                var found = stored.Local ? null : _discovery.Find(saved);
                title = ChosenName(stored, found) ?? (previous?.HasAutomaticTitle() == false ? previous.Title : null) ?? found?.Title;
                titleLocal = stored.Title is not null ? stored.Local : null;
            }

            var item = new SessionItem(sid, claudeId, title ?? (fallbackTitle.Length > 0 ? fallbackTitle : directory),
                directory, group ?? previous?.Group ?? string.Empty, previous?.Pinned ?? false, kind,
                powerShell ? "running" : "starting", now, now, null, null, null, client.DeviceId, previous?.Cols ?? 120, previous?.Rows ?? 30, 0);
            var terminal = new Terminal(settings.ScrollbackBytes, powerShell, hooks)
            {
                ControllerName = ControllerName(client),
                ActiveClaudeId = resume ?? claudeId,
                Resuming = powerShell && resume is not null,
                TitleLocal = titleLocal,
            };
            terminal.Control.TryTake(client.ConnectionId, readOnly: false);

            EventWaitHandle? returned = null;
            try
            {
                var launch = command ?? ClaudeCommand.Arguments(executable, claudeId!.Value, resume is not null, HostFiles.HooksFile);
                // A childless shell can still be loading its profile. Signal when the initial command
                // actually returns, even if Claude never starts or exits between two process polls.
                const string prefix = "-Command \"";
                int index = launch.CommandLine.IndexOf(prefix, StringComparison.Ordinal);
                if (terminal.Resuming && index >= 0)
                {
                    string name = $@"Local\DERMINAL-{sid:N}";
                    returned = new EventWaitHandle(false, EventResetMode.ManualReset, name);
                    terminal.ResumeStarted = new EventWaitHandle(false, EventResetMode.ManualReset, name + "-start");
                    static string Signal(string target) =>
                        $"try {{ & {{ $e = [Threading.EventWaitHandle]::OpenExisting('{target}'); [void]$e.Set(); $e.Dispose() }} }} catch {{}}";
                    launch.CommandLine = launch.CommandLine[..^1].Insert(index + prefix.Length, $"try {{ {Signal(name + "-start")}; ") +
                        $" }} finally {{ {Signal(name)} }}\"";
                }

                string environment = ClaudeCommand.EnvironmentBlock(sid, _hookPort, hooks ? terminal.HookToken : null, cli);
                _store.Save(item);
                terminal.Pty = ConPty.Start(launch.Executable, launch.CommandLine, directory, environment, (short)item.Cols, (short)item.Rows,
                    (bytes, length) =>
                    {
                        terminal.Output.Append(bytes.AsSpan(0, length));
                        OutputReady?.Invoke(sid);
                    });
            }
            catch (Exception ex) when (ex is Win32Exception or IOException or UnauthorizedAccessException or COMException or InvalidOperationException)
            {
                returned?.Dispose();
                terminal.ResumeStarted?.Dispose();
                _store.Remove(sid);
                CryptographicOperations.ZeroMemory(terminal.HookToken);
                _log.Write("claude_launch_failed", ex);
                return (default, "claude_launch_failed");
            }

            _items.Add(sid, item);
            _terminals.Add(sid, terminal);
            _store.Audit("control_taken", client.DeviceId, sid, client.Ip);
            Changed?.Invoke(WithTerminalState(item));
            // PowerShell can survive a failed resume. Keep the old output until Claude starts.
            if (!powerShell && previous?.ClaudeSessionId is Guid resumed)
            {
                RemoveInactiveCards(resumed);
            }

            terminal.Watch = ObserveExitAsync(sid, terminal, powerShell, returned);
            return (sid, null);
        }
    }

    private void RemoveInactiveCards(Guid conversation)
    {
        // A live shell may retain the last conversation ID even after Claude exits.
        foreach (var old in _items.Values.Where(i => i.ClaudeSessionId == conversation && !HookStatus.IsLive(i.Status)).ToArray())
        {
            Remove(old.Sid);
        }
    }

    public bool HookAllowed(Guid sid, string? token)
    {
        lock (_gate)
        {
            return !_stopping && _terminals.TryGetValue(sid, out var terminal) && terminal.HookToken.Length != 0 &&
                HostAuth.VerifyToken(terminal.HookToken, token);
        }
    }

    public void Hook(Guid sid, string @event, JsonElement payload)
    {
        if (!payload.Uuid("session_id", out Guid claudeId))
        {
            return;
        }

        string? source = @event == "SessionStart" ? payload.Text("source") : null;
        var found = source is "startup" or "clear" or "resume" ? _discovery.Find(claudeId) : null;
        lock (_gate)
        {
            if (!_terminals.TryGetValue(sid, out var terminal) || !_items.TryGetValue(sid, out var item) ||
                !HookStatus.IsLive(item.Status) || _stopping || terminal.Closing || terminal.Pty.Exited.IsCompleted)
            {
                return;
            }

            if (@event == "SessionStart")
            {
                if (source == "compact")
                {
                    return;
                }

                if (claudeId != terminal.ActiveClaudeId)
                {
                    terminal.Resuming = false;
                    var stored = _store.Names().GetValueOrDefault(claudeId);
                    string? chosen = ChosenName(stored, found);
                    if (chosen is not null)
                    {
                        terminal.TitleLocal = stored.Title is not null ? stored.Local : null;
                        item = item with { Title = chosen };
                    }
                    else if (terminal.TitleLocal is bool local && (source == "clear" || (source == "startup" && item.ClaudeSessionId is null)))
                    {
                        _store.SaveName(claudeId, item.Title, local);
                    }
                    else
                    {
                        if (source == "resume" && terminal.TitleLocal is null && found?.Title is string suggestion)
                        {
                            item = item with { Title = suggestion };
                        }

                        // A shell can keep its label without granting the next /clear a name to inherit.
                        terminal.TitleLocal = null;
                    }
                }

                if (terminal.Resuming && item.ClaudeSessionId is null)
                {
                    RemoveInactiveCards(claudeId);
                }

                terminal.ActiveClaudeId = claudeId;
                if (claudeId != item.ClaudeSessionId)
                {
                    // /clear and shell relaunches can start a different conversation on the same PTY.
                    terminal.Transcript = null;
                    item = item with { ClaudeSessionId = claudeId, Model = null, Usage = null };
                }

                if (item.Kind == "powershell" && ApprovedDirectory.Normalize(payload.Text("cwd")) is { } cwd && Directory.Exists(cwd))
                {
                    item = item with { Cwd = cwd };
                }
            }
            else if (claudeId != terminal.ActiveClaudeId || claudeId != item.ClaudeSessionId)
            {
                return;
            }
            else if (@event == "SessionEnd")
            {
                // Managed sessions also send SessionEnd on /clear; only process exit ends them.
                if (item.Kind == "powershell")
                {
                    terminal.Resuming = false;
                    terminal.ActiveClaudeId = null;
                    Save(item with { Status = "running", LastActivityAt = DateTimeOffset.UtcNow });
                }

                return;
            }

            string? transcript = ApprovedDirectory.Normalize(payload.Text("transcript_path"));
            if (transcript is not null && string.Equals(Path.GetFileName(transcript), $"{claudeId:D}.jsonl", StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(terminal.Transcript?.Path, transcript, StringComparison.OrdinalIgnoreCase))
            {
                terminal.Transcript = new(transcript);
            }

            if ((item.Status == "approval" && @event == "PreToolUse") ||
                (item.Status == "waiting" && @event is "PreToolUse" or "PostToolUse" or "PostToolUseFailure" && payload.Text("agent_id") is { Length: > 0 }))
            {
                return;
            }

            string? status = HookStatus.Map(@event, payload.Text("notification_type"));
            if (status is not null)
            {
                if (status == "approval")
                {
                    terminal.Approval++;
                }

                Save(item with { Status = status, LastActivityAt = DateTimeOffset.UtcNow });
            }
        }
    }

    public async Task<string?> InputAsync(ClientIdentity client, Guid sid, Guid id, byte[] data)
    {
        Task<(string? Error, bool Written)> pending;
        int? approval = null;
        bool escape = data is [0x1b];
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

            if (_items[sid].Status == "approval" && (escape || IsApprovalChoice(data)))
            {
                approval = terminal.Approval;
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

        var (error, written) = await pending.ConfigureAwait(false);
        if (written && approval is not null)
        {
            lock (_gate)
            {
                // A new prompt can arrive while the write is queued. Never dismiss that one.
                if (_terminals.TryGetValue(sid, out var terminal) && terminal.Approval == approval &&
                    !terminal.Closing && !terminal.Pty.Exited.IsCompleted && _items[sid] is { Status: "approval" } item)
                {
                    Save(item with { Status = escape ? "waiting" : "working", LastActivityAt = DateTimeOffset.UtcNow });
                }
            }
        }

        return error;
    }

    private static bool IsApprovalChoice(ReadOnlySpan<byte> data)
    {
        if (data is [>= (byte)'1' and <= (byte)'9', ..])
        {
            data = data[1..];
            if (data.IsEmpty)
            {
                return true;
            }
        }

        return data.SequenceEqual("\r"u8) || data.SequenceEqual("\n"u8) || data.SequenceEqual("\r\n"u8);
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
            terminal.ControllerName = ControllerName(client);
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
        if (action == "rename")
        {
            return Rename(client, sid, value.StringValue(), "derminal");
        }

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

    // "temporary" lasts for this run, "derminal" is saved here, and "claude" also names the conversation itself.
    public string? Rename(ClientIdentity client, Guid sid, string? value, string? scope)
    {
        string name = value?.Trim() ?? string.Empty;
        Guid conversation;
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

            if (value is null || name.Length > 256 || name.Any(char.IsControl) || (name.Length == 0 && scope != "temporary"))
            {
                return "invalid_value";
            }

            switch (scope)
            {
                case "temporary":
                    if (!_terminals.TryGetValue(sid, out var terminal) || !HookStatus.IsLive(item.Status))
                    {
                        return "not_running";
                    }

                    terminal.TemporaryTitle = name.Length == 0 ? null : name;
                    Changed?.Invoke(WithTerminalState(item));
                    return null;
                case "derminal":
                    SaveTitle(item with { Title = name });
                    return null;
                case "claude":
                    if (item.ClaudeSessionId is not Guid id)
                    {
                        return "claude_name_unavailable";
                    }

                    conversation = id;
                    break;
                default:
                    return "invalid_value";
            }
        }

        // Keep the file work outside the main lock. Change nothing here if Claude's file could not be named.
        lock (_claudeRename)
        {
            if (!_discovery.Rename(conversation, name))
            {
                return "claude_name_unavailable";
            }

            lock (_gate)
            {
                // The session can close, resume or move to another conversation while the file is written.
                _store.SaveName(conversation, name, local: false);
                foreach (var item in _items.Values.Where(item => item.ClaudeSessionId == conversation).ToArray())
                {
                    SaveTitle(item with { Title = name }, local: false);
                }
            }
        }

        return null;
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
            foreach (var terminal in terminals)
            {
                CryptographicOperations.ZeroMemory(terminal.HookToken);
            }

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

    private async Task ObserveExitAsync(Guid sid, Terminal terminal, bool powerShell, EventWaitHandle? returned)
    {
        if (powerShell)
        {
            using var started = terminal.ResumeStarted;
            void Update(string activity, bool finished = false)
            {
                bool hooklessResume = activity == "claude" && terminal.HookToken.Length == 0 && started?.WaitOne(0) == true;
                lock (_gate)
                {
                    if (!_stopping && !terminal.Closing && !terminal.Pty.Exited.IsCompleted && _items.TryGetValue(sid, out var item))
                    {
                        if (finished && !terminal.Resuming)
                        {
                            return; // SessionEnd already released it; a new conversation may be running.
                        }

                        if (hooklessResume && terminal.Resuming && terminal.ActiveClaudeId is Guid resumed)
                        {
                            RemoveInactiveCards(resumed);
                        }

                        // A profile can run its own Claude probe before our resume command starts.
                        bool returnedToShell = finished || (activity == "powershell" && terminal.Activity == "claude" &&
                            (!terminal.Resuming || item.ClaudeSessionId == terminal.ActiveClaudeId));
                        terminal.Activity = activity;
                        if (returnedToShell)
                        {
                            // SessionEnd may be missing after a crash or an interrupted hook.
                            terminal.Resuming = false;
                            terminal.ActiveClaudeId = null;
                            if (item.Status is "working" or "waiting" or "approval")
                            {
                                Save(item with { Status = "running", LastActivityAt = DateTimeOffset.UtcNow });
                                return;
                            }
                        }

                        Changed?.Invoke(WithTerminalState(item));
                    }
                }
            }

            var monitor = ClaudeMonitor.WatchAsync(terminal.Pty, _discovery, _log, activity => Update(activity));
            if (returned is not null)
            {
                var signal = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                var wait = ThreadPool.RegisterWaitForSingleObject(returned, (_, _) => signal.TrySetResult(), null, Timeout.Infinite, true);
                var completed = await Task.WhenAny(monitor, signal.Task).ConfigureAwait(false);
                wait.Unregister(null);
                returned.Dispose();
                if (completed == signal.Task)
                {
                    Update("powershell", finished: true);
                }
            }

            await monitor.ConfigureAwait(false);
        }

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
                string program = powerShell ? "PowerShell" : "Claude Code";
                string? reason = status != "error" ? null
                    : code is null ? $"The host could not read the {program} exit status."
                    : terminal.Output.Range.End == 0 ? $"{program} exited without writing terminal output."
                    : $"{program} exited unexpectedly. Check the terminal output for details.";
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
            Refresh(sid, transcript, includeFinalLine: true);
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

    private void Refresh(Guid sid, TranscriptFile transcript, bool includeFinalLine = false)
    {
        lock (transcript)
        {
            var (model, usage) = transcript.Refresh(includeFinalLine);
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

    private string? ControllerName(ClientIdentity client) =>
        !client.Local && Guid.TryParse(client.DeviceId, out var id) ? _store.DeviceName(id) : null;

    private SessionItem WithTerminalState(SessionItem item)
    {
        if (!_terminals.TryGetValue(item.Sid, out var terminal))
        {
            return item;
        }

        bool live = HookStatus.IsLive(item.Status);
        string? temporary = live ? terminal.TemporaryTitle : null;
        return item with
        {
            Title = temporary ?? item.Title,
            SavedTitle = temporary is null ? null : item.Title,
            Offset = terminal.Output.Range.End,
            ControllerConnectionId = item.Controller is null ? null : terminal.Control.Owner,
            ControllerName = item.Controller is null ? null : terminal.ControllerName,
            Activity = live ? terminal.Activity : null,
        };
    }

    // A saved name replaces a temporary one. Otherwise the rename would seem to do nothing.
    private void SaveTitle(SessionItem item, bool local = true)
    {
        if (_terminals.TryGetValue(item.Sid, out var terminal))
        {
            terminal.TemporaryTitle = null;
            terminal.TitleLocal = local;
        }

        if (item.ClaudeSessionId is Guid conversation)
        {
            _store.SaveName(conversation, item.Title, local);
        }

        Save(item);
    }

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

    private sealed class Subscription(SessionManager owner, Action<SessionItem> changed, Action<Guid> removed) : IDisposable
    {
        private bool _disposed;

        public void Dispose()
        {
            lock (owner._gate)
            {
                if (!_disposed)
                {
                    owner.Changed -= changed;
                    owner.Removed -= removed;
                    _disposed = true;
                }
            }
        }
    }

    private sealed class Terminal(int capacity, bool powerShell, bool hooks)
    {
        public ConPty Pty { get; set; } = null!;
        public Task Watch { get; set; } = Task.CompletedTask;
        public ByteRing Output { get; } = new(capacity);
        public ControlLease Control { get; } = new();
        public string? ControllerName { get; set; }
        public string? TemporaryTitle { get; set; }
        public bool? TitleLocal { get; set; } // null: no name to carry, true: DERMINAL only, false: shared
        public byte[] HookToken { get; } = hooks ? HostAuth.NewToken() : [];
        public Guid? ActiveClaudeId { get; set; }
        public bool Resuming { get; set; }
        public EventWaitHandle? ResumeStarted { get; set; }
        public int Approval { get; set; }
        public string Activity { get; set; } = powerShell ? "unknown" : "claude";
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
