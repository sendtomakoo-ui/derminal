using System.Diagnostics;
using System.Text.Json;

namespace Derminal.Host;

internal sealed class ClaudeDiscovery(string claudeHome)
{
    private readonly string _projects = Path.Combine(claudeHome, "projects");
    private readonly string _registry = Path.Combine(claudeHome, "sessions");

    public LiveSession[] Live() => ReadLive().OrderByDescending(static item => item.UpdatedAt).Take(256).ToArray();

    public bool IsSessionLive(Guid id) => ReadLive().Any(item => item.SessionId == id);

    private IEnumerable<LiveSession> ReadLive()
    {
        if (!Directory.Exists(_registry))
        {
            yield break;
        }

        foreach (string path in Directory.EnumerateFiles(_registry, "*.json", FileOptions))
        {
            if (!int.TryParse(Path.GetFileNameWithoutExtension(path), System.Globalization.CultureInfo.InvariantCulture, out int pid) ||
                pid <= 0 || !IsAlive(pid))
            {
                continue;
            }

            LiveSession? session = null;
            try
            {
                using var file = JsonLines.Open(path);
                if (file.Length > 64 * 1024)
                {
                    continue;
                }

                using var doc = JsonDocument.Parse(file);
                var row = doc.RootElement;
                if (row.Integer("pid", out int jsonPid) && jsonPid == pid && row.Uuid("sessionId", out var sessionId) &&
                    Limit(row.Text("cwd"), 4096) is { Length: > 0 } cwd)
                {
                    session = new(pid, sessionId, cwd, Limit(row.Text("name"), 256), Limit(row.Text("status"), 64),
                        Timestamp(row.Field("updatedAt")), Limit(row.Text("kind"), 64));
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
            {
                // Claude can remove or rewrite a session file during the scan.
            }

            if (session is not null)
            {
                yield return session;
            }
        }
    }

    public ResumableSession[] Resumable()
    {
        var candidates = Projects().SelectMany(static dir => Directory.EnumerateFiles(dir, "*.jsonl", FileOptions))
            .Take(4096).Where(static file => Guid.TryParseExact(Path.GetFileNameWithoutExtension(file), "D", out _))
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

    private IEnumerable<string> Projects() => Directory.Exists(_projects)
        ? Directory.EnumerateDirectories(_projects, "*", FileOptions).Take(1024)
        : [];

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
            });
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }

        return cwd is { Length: > 0 } && prompt is { Length: > 0 } && Guid.TryParseExact(Path.GetFileNameWithoutExtension(path), "D", out Guid id)
            ? new(id, cwd, prompt, modified) : null;
    }

    private static bool IsAlive(int pid)
    {
        try
        {
            using var process = Process.GetProcessById(pid);
            return !process.HasExited;
        }
        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            return false;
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
