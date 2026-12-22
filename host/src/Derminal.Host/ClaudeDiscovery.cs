using System.Diagnostics;
using System.Text.Json;

namespace Derminal.Host;

internal sealed class ClaudeDiscovery(string claudeHome, HostLog? log = null)
{
    private readonly string _projects = Path.Combine(claudeHome, "projects");
    private readonly string _registry = Path.Combine(claudeHome, "sessions");

    public (LiveSession[] Live, ResumableSession[] Resumable) Discover(IEnumerable<Guid> managed, Func<Process, bool>? shellChild = null)
    {
        var active = managed.ToHashSet();
        var live = ReadLive(shellChild).ToArray();
        active.UnionWith(live.Where(static row => row.ShellChild).Select(static row => row.Session.SessionId));
        var external = live.Select(static row => row.Session).Where(item => !active.Contains(item.SessionId)).ToArray();
        active.UnionWith(external.Select(static item => item.SessionId));
        return (external.OrderByDescending(static item => item.UpdatedAt).Take(256).ToArray(), Resumable(active));
    }

    public bool IsSessionLive(Guid id) => ReadLive().Any(row => row.Session.SessionId == id);

    private IEnumerable<(LiveSession Session, bool ShellChild)> ReadLive(Func<Process, bool>? shellChild = null)
    {
        foreach (string path in Entries(_registry, "*.json"))
        {
            if (!int.TryParse(Path.GetFileNameWithoutExtension(path), System.Globalization.CultureInfo.InvariantCulture, out int pid) ||
                pid <= 0)
            {
                continue;
            }

            LiveSession? session;
            bool owned;
            try
            {
                using var process = Process.GetProcessById(pid);
                session = ReadRegistration(pid, process.StartTime.ToUniversalTime());
                if (session is null || process.HasExited)
                {
                    continue;
                }

                owned = shellChild?.Invoke(process) == true;
            }
            catch (Exception ex) when (ex is ArgumentException or InvalidOperationException)
            {
                // The process exited between enumeration and opening its handle.
                continue;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or System.ComponentModel.Win32Exception)
            {
                log?.Write("claude_discovery_failed", ex);
                continue;
            }

            yield return (session, owned);
        }
    }

    private ResumableSession[] Resumable(HashSet<Guid> active)
    {
        var candidates = Projects().SelectMany(static dir => Entries(dir, "*.jsonl"))
            .Where(file => Guid.TryParseExact(Path.GetFileNameWithoutExtension(file), "D", out Guid id) &&
                id != Guid.Empty && !active.Contains(id))
            .Select(static file => (File: file, Modified: Modified(file)))
            .OrderByDescending(static item => item.Modified).Take(128);
        return candidates.Select(static item => ReadConversation(item.File, item.Modified))
            .OfType<ResumableSession>().ToArray();
    }

    public ResumableSession? Find(Guid id)
    {
        string name = $"{id:D}.jsonl";
        foreach (string dir in Projects())
        {
            string file = Path.Combine(dir, name);
            if (File.Exists(file) && ReadConversation(file, Modified(file)) is { } item)
            {
                return item;
            }
        }

        return null;
    }

    public static string? Prompt(JsonElement row)
    {
        if (row.Text("type") != "user" || row.Field("isMeta").ValueKind == JsonValueKind.True ||
            row.Field("isSidechain").ValueKind == JsonValueKind.True)
        {
            return null;
        }

        var content = row.Field("message").Field("content");
        if (content.ValueKind == JsonValueKind.Array)
        {
            return content.EnumerateArray().Where(static item => item.Text("type") == "text")
                .Select(static item => item.Text("text")).FirstOrDefault(static text => !string.IsNullOrWhiteSpace(text));
        }

        string? value = content.StringValue();
        return string.IsNullOrWhiteSpace(value) ? null : value;
    }

    private static readonly EnumerationOptions FileOptions = new() { IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint };

    private IEnumerable<string> Projects() => Entries(_projects);

    internal static IEnumerable<string> Entries(string directory, string? filePattern = null)
    {
        try
        {
            return filePattern is null ? Directory.EnumerateDirectories(directory, "*", FileOptions)
                : Directory.EnumerateFiles(directory, filePattern, FileOptions);
        }
        catch (DirectoryNotFoundException)
        {
            // A project can disappear after enumeration of its parent.
            return [];
        }
    }

    private static ResumableSession? ReadConversation(string path, DateTimeOffset modified)
    {
        string? cwd = null;
        string? prompt = null;
        try
        {
            using var stream = JsonLines.Open(path);
            new JsonLines(128 * 1024).Read(stream, 256 * 1024, line =>
            {
                try
                {
                    using var doc = JsonDocument.Parse(line);
                    var row = doc.RootElement;
                    if (cwd is null && row.Text("cwd") is { } candidate && !string.IsNullOrWhiteSpace(candidate))
                    {
                        cwd = Limit(candidate, 4096);
                    }

                    prompt ??= Limit(Prompt(row), 512);
                }
                catch (JsonException)
                {
                    // Skip incomplete or invalid JSON rows.
                }

                return cwd is null || prompt is null;
            }, includeFinalLine: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }

        return cwd is { Length: > 0 } && prompt is { Length: > 0 } && Guid.TryParseExact(Path.GetFileNameWithoutExtension(path), "D", out Guid id)
            ? new(id, cwd, prompt, modified) : null;
    }

    internal LiveSession? ReadRegistration(int pid, DateTimeOffset processStart)
    {
        string path = Path.Combine(_registry, pid.ToString(System.Globalization.CultureInfo.InvariantCulture) + ".json");
        try
        {
            using var file = JsonLines.Open(path);
            // A stale registration can have the same PID as a completely unrelated new process.
            if (file.Length > 64 * 1024 || File.GetLastWriteTimeUtc(file.SafeFileHandle) < processStart.UtcDateTime)
            {
                return null;
            }

            using var doc = JsonDocument.Parse(file);
            var row = doc.RootElement;
            if (Timestamp(row.Field("startedAt")) is { } started && started.ToUnixTimeMilliseconds() < processStart.ToUnixTimeMilliseconds())
            {
                return null;
            }

            return row.Integer("pid", out int jsonPid) && jsonPid == pid && row.Uuid("sessionId", out var sessionId) &&
                Limit(row.Text("cwd"), 4096) is { Length: > 0 } cwd
                ? new(pid, sessionId, cwd, Limit(row.Text("name"), 256), Limit(row.Text("status"), 64),
                    Timestamp(row.Field("updatedAt")), Limit(row.Text("kind"), 64))
                : null;
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            // Most Node processes have no Claude registration. A live one can also disappear during a scan.
            return null;
        }
    }

    private static DateTimeOffset Modified(string path)
    {
        try
        {
            return File.GetLastWriteTimeUtc(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return DateTimeOffset.MinValue;
        }
    }

    private static DateTimeOffset? Timestamp(JsonElement value) => value.ValueKind switch
    {
        JsonValueKind.Number when value.TryGetInt64(out long millis) && millis is >= -62135596800000 and <= 253402300799999 =>
            DateTimeOffset.FromUnixTimeMilliseconds(millis),
        JsonValueKind.String when value.TryGetDateTimeOffset(out var timestamp) => timestamp,
        _ => null,
    };

    private static string? Limit(string? value, int maximum) => value?.Length > maximum ? value[..maximum] : value;
}

internal sealed record LiveSession(int Pid, Guid SessionId, string Cwd, string? Name, string? Status, DateTimeOffset? UpdatedAt, string? Kind);
internal sealed record ResumableSession(Guid ClaudeSessionId, string Cwd, string Prompt, DateTimeOffset Mtime);
