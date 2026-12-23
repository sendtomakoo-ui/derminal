using System.Buffers;
using System.Buffers.Binary;
using System.Text.Json;

namespace Derminal.Host;

internal sealed class ByteRing(int capacity)
{
    private readonly byte[] _bytes = new byte[capacity > 0 ? capacity : throw new ArgumentOutOfRangeException(nameof(capacity))];
    private readonly object _gate = new();
    private ulong _end;

    public (ulong Start, ulong End) Range
    {
        get
        {
            lock (_gate)
            {
                return (Start, _end);
            }
        }
    }

    private ulong Start => _end - Math.Min(_end, (ulong)_bytes.Length);

    public void Append(ReadOnlySpan<byte> data)
    {
        lock (_gate)
        {
            _end += (ulong)data.Length;
            data = data[^Math.Min(data.Length, _bytes.Length)..];
            int index = (int)((_end - (ulong)data.Length) % (ulong)_bytes.Length);
            int head = Math.Min(data.Length, _bytes.Length - index);
            data[..head].CopyTo(_bytes.AsSpan(index));
            data[head..].CopyTo(_bytes);
        }
    }

    public (ulong Start, ulong End) ReplayRange()
    {
        lock (_gate)
        {
            ulong start = Start;
            if (start > 0)
            {
                // Leave room for output arriving between the reset and the first replay frame.
                start += (_end - start) / 4;
                for (int i = 0; i < 3 && start < _end && (_bytes[start % (ulong)_bytes.Length] & 0xC0) == 0x80; i++)
                {
                    start++;
                }
            }

            return (start, _end);
        }
    }

    public RingRead Read(ulong from, int maximum)
    {
        lock (_gate)
        {
            ulong start = Start;
            bool reset = from < start || from > _end;
            from = reset ? start : from;
            int count = (int)Math.Min(_end - from, (ulong)maximum);
            if (count == 0)
            {
                return new(reset, from, _end, []);
            }

            byte[] copy = new byte[count];
            int index = (int)(from % (ulong)_bytes.Length);
            int head = Math.Min(count, _bytes.Length - index);
            _bytes.AsSpan(index, head).CopyTo(copy);
            _bytes.AsSpan(0, count - head).CopyTo(copy.AsSpan(head));
            return new(reset, from, _end, copy);
        }
    }
}

internal readonly record struct RingRead(bool Reset, ulong From, ulong End, byte[] Data);

internal sealed class InputDedupe
{
    // Only the session's input writer uses these collections.
    private const int Capacity = 4096;
    private readonly HashSet<Guid> _applied = [];
    private readonly Queue<Guid> _order = new();

    public void Apply(Guid id, Action write)
    {
        if (_applied.Contains(id))
        {
            return;
        }

        write();
        if (_order.Count == Capacity)
        {
            _applied.Remove(_order.Dequeue());
        }

        _applied.Add(id);
        _order.Enqueue(id);
    }
}

internal sealed class ControlLease
{
    public Guid? Owner { get; private set; }

    public bool TryTake(Guid connection, bool readOnly)
    {
        if (readOnly)
        {
            return false;
        }

        Owner = connection;
        return true;
    }

    public bool Allows(Guid connection, bool readOnly) => !readOnly && Owner == connection;

    public bool Release(Guid connection)
    {
        if (Owner != connection)
        {
            return false;
        }

        Owner = null;
        return true;
    }
}

internal static class OutputFrame
{
    public const int HeaderBytes = 25;

    public static byte[] Encode(Guid sid, ulong offset, ReadOnlySpan<byte> data)
    {
        byte[] frame = new byte[HeaderBytes + data.Length];
        frame[0] = 1;
        sid.TryWriteBytes(frame.AsSpan(1, 16), bigEndian: true, out _);
        BinaryPrimitives.WriteUInt64BigEndian(frame.AsSpan(17, 8), offset);
        data.CopyTo(frame.AsSpan(HeaderBytes));
        return frame;
    }

    public static bool TryDecode(ReadOnlySpan<byte> frame, out Guid sid, out ulong offset, out ReadOnlySpan<byte> data)
    {
        sid = default;
        offset = 0;
        data = default;
        if (frame.Length < HeaderBytes || frame[0] != 1)
        {
            return false;
        }

        sid = new Guid(frame.Slice(1, 16), bigEndian: true);
        offset = BinaryPrimitives.ReadUInt64BigEndian(frame.Slice(17, 8));
        data = frame[HeaderBytes..];
        return true;
    }
}

internal static class WireJson
{
    public static JsonSerializerOptions Options { get; } = new(JsonSerializerDefaults.Web)
    {
        DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
    };

    public static SessionItem ForWire(SessionItem item) => item.Activity is "claude" or "powershell" or "unknown"
        ? item : item with { Activity = "unknown" };

    // The socket writer finishes each send before advancing this iterator and reusing the page buffer.
    public static IEnumerable<ReadOnlyMemory<byte>> SessionPages(SessionItem[] items, bool paged, int budget, HostLog log)
    {
        var page = new ArrayBufferWriter<byte>();
        int index = 0;
        bool more;
        do
        {
            page.ResetWrittenCount();
            page.Write("{\"t\":\"sessions\",\"items\":["u8);
            int header = page.WrittenCount;
            bool hasItems = false;
            while (index < items.Length)
            {
                var session = ForWire(items[index]);
                byte[] item = JsonSerializer.SerializeToUtf8Bytes(session, Options);
                int suffix = paged && index + 1 < items.Length ? "],\"more\":true}"u8.Length : "]}"u8.Length;
                if (item.Length >= budget - header - suffix)
                {
                    // Keep identity and live state even when metadata cannot fit on an empty page.
                    log.Write("session_item_truncated");
                    item = JsonSerializer.SerializeToUtf8Bytes(session with
                    {
                        Title = session.Title is { Length: > 0 and <= 256 } ? session.Title : "…",
                        SavedTitle = session.SavedTitle is { Length: > 256 } ? "…" : session.SavedTitle,
                        Cwd = string.Empty, Group = string.Empty, Model = null, Reason = null,
                    }, Options);
                }

                if (item.Length >= budget - page.WrittenCount - (hasItems ? 1 : 0) - suffix)
                {
                    if (!paged)
                    {
                        log.Write("sessions_truncated");
                        break;
                    }

                    if (hasItems)
                    {
                        break;
                    }

                    // Even a page of its own cannot carry this record. Do not loop or send an oversized frame.
                    log.Write("session_item_too_large");
                    index++;
                    continue;
                }

                if (hasItems)
                {
                    page.Write(","u8);
                }

                page.Write(item);
                hasItems = true;
                index++;
            }

            more = paged && index < items.Length;
            page.Write(more ? "],\"more\":true}"u8 : "]}"u8);
            yield return page.WrittenMemory;
        }
        while (more);
    }

    public static JsonElement Field(this JsonElement obj, string name) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(name, out var value) ? value : default;

    public static string? Text(this JsonElement obj, string name) => obj.Field(name).StringValue();

    public static string? StringValue(this JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.String)
        {
            return null;
        }

        try
        {
            return value.GetString();
        }
        catch (InvalidOperationException)
        {
            // JSON parsing can defer detection of an unpaired Unicode escape until GetString.
            return null;
        }
    }

    public static bool Uuid(this JsonElement obj, string name, out Guid value) =>
        Guid.TryParseExact(obj.Text(name), "D", out value) && value != Guid.Empty;

    public static bool Boolean(this JsonElement obj, string name, out bool value)
    {
        var field = obj.Field(name);
        value = field.ValueKind == JsonValueKind.True;
        return field.ValueKind is JsonValueKind.True or JsonValueKind.False;
    }

    public static bool Integer(this JsonElement obj, string name, out int value)
    {
        var field = obj.Field(name);
        value = 0;
        return field.ValueKind == JsonValueKind.Number && field.TryGetInt32(out value);
    }
}
