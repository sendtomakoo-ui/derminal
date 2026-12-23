using System.Buffers;
using System.Text.Json;

namespace Derminal.Host;

internal static class HookStatus
{
    public static string? Map(string @event, string? notification) => @event switch
    {
        "SessionStart" => "running",
        "UserPromptSubmit" or "PreToolUse" or "PostToolUse" or "PostToolUseFailure" => "working",
        "PermissionRequest" => "approval",
        "Notification" when notification == "permission_prompt" => "approval",
        "Notification" when notification is "idle_prompt" or "elicitation_dialog" or "elicitation_url_dialog" => "waiting",
        "Stop" or "StopFailure" or "Interrupt" => "waiting",
        _ => null,
    };

    public static string Exit(int code, bool closeRequested) => (code, closeRequested) switch
    {
        (_, true) or (unchecked((int)0xC000013A), false) => "stopped",
        (0, false) => "completed",
        _ => "error",
    };

    public static bool IsLive(string status) => status is "starting" or "running" or "working" or "waiting" or "approval";
}

internal sealed record TokenUsage(long Input, long Output, long CacheRead, long CacheCreate)
{
    public static TokenUsage operator +(TokenUsage a, TokenUsage b) => new(
        a.Input + b.Input, a.Output + b.Output, a.CacheRead + b.CacheRead, a.CacheCreate + b.CacheCreate);

    public static TokenUsage operator -(TokenUsage a, TokenUsage b) => new(
        a.Input - b.Input, a.Output - b.Output, a.CacheRead - b.CacheRead, a.CacheCreate - b.CacheCreate);
}

internal sealed class TranscriptStats
{
    private readonly Dictionary<string, TokenUsage> _messages = new(StringComparer.Ordinal);
    public string? Model { get; private set; }
    public TokenUsage? Usage { get; private set; }

    public void AddLine(ReadOnlySpan<byte> line)
    {
        try
        {
            using var document = JsonDocument.Parse(line.ToArray());
            var row = document.RootElement;
            var message = row.Field("message");
            if (row.Text("type") != "assistant" || message.ValueKind != JsonValueKind.Object)
            {
                return;
            }

            Model = message.Text("model") ?? Model;
            var usage = message.Field("usage");
            var input = ReadCount(usage, "input_tokens");
            var output = ReadCount(usage, "output_tokens");
            var cacheRead = ReadCount(usage, "cache_read_input_tokens");
            var cacheCreate = ReadCount(usage, "cache_creation_input_tokens");
            if (input is null && output is null && cacheRead is null && cacheCreate is null)
            {
                return;
            }

            var item = new TokenUsage(input ?? 0, output ?? 0, cacheRead ?? 0, cacheCreate ?? 0);
            var totals = Usage ?? new TokenUsage(0, 0, 0, 0);
            // Count only the latest usage for each message ID.
            if (message.Text("id") is { Length: > 0 } id)
            {
                if (_messages.TryGetValue(id, out var previous))
                {
                    totals -= previous;
                }

                _messages[id] = item;
            }

            Usage = totals + item;
        }
        catch (JsonException)
        {
            // Skip rows that contain invalid JSON.
        }
    }

    private static long? ReadCount(JsonElement usage, string name)
    {
        var count = usage.Field(name);
        return count.ValueKind == JsonValueKind.Number && count.TryGetInt32(out int result) ? Math.Max(0, result) : null;
    }
}

internal sealed class TranscriptFile(string path)
{
    private JsonLines _lines = new(4 * 1024 * 1024);
    private TranscriptStats _stats = new();

    public string Path { get; } = path;

    public (string? Model, TokenUsage? Usage) Refresh(bool includeFinalLine = false)
    {
        try
        {
            using var stream = JsonLines.Open(Path);
            if (stream.Length < _lines.Position)
            {
                _lines = new(4 * 1024 * 1024);
                _stats = new();
            }

            _lines.Read(stream, 4 * 1024 * 1024, line =>
            {
                _stats.AddLine(line.Span);
                return true;
            }, includeFinalLine);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Retry on the next refresh if Claude creates or replaces the file between hooks.
        }

        return (_stats.Model, _stats.Usage);
    }
}

internal sealed class JsonLines(int lineLimit)
{
    private readonly ArrayBufferWriter<byte> _line = new();
    private bool _skip;
    public long Position { get; private set; }

    public static FileStream Open(string path) => new(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);

    public void Read(Stream stream, int maximumBytes, Func<ReadOnlyMemory<byte>, bool> visit, bool includeFinalLine = false)
    {
        stream.Position = Position;
        byte[] chunk = new byte[8192];
        int read;
        while (maximumBytes > 0 && (read = stream.Read(chunk, 0, Math.Min(chunk.Length, maximumBytes))) > 0)
        {
            maximumBytes -= read;
            Position += read;
            var buffer = chunk.AsSpan(0, read);
            while (!buffer.IsEmpty)
            {
                int end = buffer.IndexOf((byte)'\n');
                var part = end < 0 ? buffer : buffer[..end];
                if (!_skip && part.Length <= lineLimit - _line.WrittenCount)
                {
                    _line.Write(part);
                }
                else
                {
                    _skip = true;
                }

                if (end < 0)
                {
                    break;
                }

                bool keepReading = _skip || _line.WrittenCount == 0 || visit(_line.WrittenMemory);
                _skip = false;
                _line.Clear();
                buffer = buffer[(end + 1)..];
                if (!keepReading)
                {
                    Position -= buffer.Length;
                    return;
                }
            }
        }

        // Only discovery snapshots and exited sessions can consume a row without a trailing newline.
        if (includeFinalLine && !_skip && _line.WrittenCount > 0 && Position == stream.Length)
        {
            visit(_line.WrittenMemory);
            _line.Clear();
        }
    }
}
