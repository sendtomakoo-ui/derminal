using System.Net;
using System.Net.WebSockets;
using System.Text.Json;

namespace Derminal.Host;

internal sealed class WireConnection : IAsyncDisposable
{
    private const int SendBudget = 2 * 1024 * 1024;
    private const int MaxClientMessage = 512 * 1024; // 64 KiB of input plus worst-case JSON escaping
    private const int OutputChunk = 16 * 1024;
    private const int MaxQueuedSnapshots = 4; // Bound retained item arrays per client; deferred snapshots don't count against SendBudget.
    private readonly WebSocket _socket;
    private readonly CancellationTokenSource _closed;
    private readonly SemaphoreSlim _wake = new(0, 1);
    private readonly object _gate = new();
    private readonly Queue<Outgoing> _control = new();
    private readonly Dictionary<Guid, Subscription> _subs = [];
    private readonly Task _writer;
    private int _queuedBytes;
    private int _queuedSnapshots;
    private int _nextSub;
    private volatile bool _finishQueued;
    private bool _disposed;

    public WireConnection(WebSocket socket, IPAddress ip, bool local, CancellationToken aborted)
    {
        _socket = socket;
        _closed = CancellationTokenSource.CreateLinkedTokenSource(aborted);
        Ip = ip;
        Local = local;
        _writer = WriteAsync();
    }

    public Guid Id { get; } = Guid.NewGuid();
    public IPAddress Ip { get; }
    public bool Local { get; }
    public ClientIdentity? Identity { get; set; }
    public bool SnapshotPages { get; set; }
    public CancellationToken Cancellation => _closed.Token;

    public async Task<JsonDocument?> ReadAsync(CancellationToken cancellation)
    {
        using var message = new MemoryStream();
        byte[] slice = new byte[8192];
        ValueWebSocketReceiveResult result;
        do
        {
            result = await _socket.ReceiveAsync(slice.AsMemory(), cancellation).ConfigureAwait(false);
            if (result.MessageType == WebSocketMessageType.Close)
            {
                End();
                return null;
            }

            if (result.MessageType != WebSocketMessageType.Text || message.Length + result.Count > MaxClientMessage)
            {
                throw new JsonException("Invalid client message type or size.");
            }

            message.Write(slice, 0, result.Count);
        }
        while (!result.EndOfMessage);

        return JsonDocument.Parse(message.GetBuffer().AsMemory(0, (int)message.Length));
    }

    public void Send(object message, bool sensitive = false) => Enqueue(new(Encode(message), Binary: false, Sensitive: sensitive));

    public void SendSnapshot(SessionItem[] items, HostLog log) =>
        Enqueue(new([], Binary: false, Pages: WireJson.SessionPages(items, SnapshotPages, SendBudget, log)));

    private void Enqueue(Outgoing outgoing)
    {
        lock (_gate)
        {
            if (_disposed || _finishQueued)
            {
                return;
            }

            if (outgoing.Data.Length > SendBudget - _queuedBytes || (outgoing.Pages is not null && _queuedSnapshots >= MaxQueuedSnapshots))
            {
                _socket.Abort();
                _closed.Cancel();
                return;
            }

            _control.Enqueue(outgoing);
            _queuedBytes += outgoing.Data.Length;
            if (outgoing.Pages is not null)
            {
                _queuedSnapshots++;
            }

            Wake();
        }
    }

    public void End(object? message = null)
    {
        lock (_gate)
        {
            if (_disposed || _finishQueued)
            {
                return;
            }

            _finishQueued = true;
            _control.Clear();
            _subs.Clear();
            _queuedBytes = 0;
            _queuedSnapshots = 0;
            _control.Enqueue(new(message is null ? [] : Encode(message), Binary: false, Sensitive: true, Final: true));
            _closed.CancelAfter(TimeSpan.FromSeconds(1));
            Wake();
        }
    }

    public void Subscribe(Guid sid, ByteRing? ring, ulong from)
    {
        if (ring is null)
        {
            if (from != 0)
            {
                Send(new { t = "reset", sid, from = 0 });
            }

            return;
        }

        lock (_gate)
        {
            if (!_disposed && !_finishQueued)
            {
                _subs[sid] = new(ring, from, ring.Range.End);
                Wake();
            }
        }
    }

    public void Unsubscribe(Guid sid)
    {
        lock (_gate)
        {
            _subs.Remove(sid);
        }
    }

    public void Signal(Guid sid)
    {
        lock (_gate)
        {
            if (!_disposed && _subs.ContainsKey(sid))
            {
                Wake();
            }
        }
    }

    public async ValueTask DisposeAsync()
    {
        lock (_gate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            if (!_finishQueued)
            {
                _closed.Cancel();
            }
        }

        try
        {
            await _writer.ConfigureAwait(false);
        }
        finally
        {
            _socket.Dispose();
            _wake.Dispose();
            _closed.Dispose();
        }
    }

    private async Task WriteAsync()
    {
        var cancellation = _closed.Token;
        bool sentClose = false;
        try
        {
            while (!cancellation.IsCancellationRequested)
            {
                Outgoing? next;
                lock (_gate)
                {
                    ApplyFlowLimit();
                    if (_control.TryDequeue(out var control))
                    {
                        next = control;
                        _queuedBytes -= control.Final ? 0 : control.Data.Length;
                        if (control.Pages is not null)
                        {
                            _queuedSnapshots--;
                        }
                    }
                    else
                    {
                        next = NextOutput();
                    }
                }

                if (next is not { } outgoing)
                {
                    await _wake.WaitAsync(cancellation).ConfigureAwait(false);
                    continue;
                }

                if (outgoing.Pages is { } pages)
                {
                    // Keep all pages in one queue position, but hold only one encoded page at a time.
                    foreach (var page in pages)
                    {
                        if (_finishQueued)
                        {
                            break;
                        }

                        await _socket.SendAsync(page, WebSocketMessageType.Text, WebSocketMessageFlags.EndOfMessage, cancellation).ConfigureAwait(false);
                    }
                }
                else if (outgoing.Data.Length > 0)
                {
                    var flags = WebSocketMessageFlags.EndOfMessage;
                    if (outgoing.Sensitive)
                    {
                        flags |= WebSocketMessageFlags.DisableCompression;
                    }

                    await _socket.SendAsync(outgoing.Data.AsMemory(), outgoing.Binary ? WebSocketMessageType.Binary : WebSocketMessageType.Text,
                        flags, cancellation).ConfigureAwait(false);
                }

                if (outgoing.Final)
                {
                    await _socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, string.Empty, cancellation).ConfigureAwait(false);
                    sentClose = true;
                    break;
                }
            }
        }
        catch (Exception ex) when (ex is OperationCanceledException or WebSocketException or IOException or ObjectDisposedException)
        {
            // End the connection if a send or receive fails.
        }
        finally
        {
            // Canceling a pending receive aborts the socket. The peer could miss the final text and close frames.
            // End limits the wait for the peer to one second.
            if (!sentClose)
            {
                await _closed.CancelAsync().ConfigureAwait(false);
            }
        }
    }

    private void ApplyFlowLimit()
    {
        ulong limit = (ulong)(SendBudget - _queuedBytes);
        ulong pending = 0;
        foreach (var sub in _subs.Values)
        {
            pending += Backlog(sub);
        }

        if (pending <= limit)
        {
            return;
        }

        // Only sort when over budget. Replaying bytes don't count against the live backlog.
        foreach (var sub in _subs.Values.OrderByDescending(Backlog))
        {
            ulong end = sub.Ring.Range.End;
            ulong from = Math.Max(sub.From, sub.ReplayThrough);
            if (end <= from)
            {
                continue;
            }

            sub.Reset = true;
            sub.ReplayThrough = end;
            if (end - from >= pending - limit)
            {
                break;
            }

            pending -= end - from;
        }
    }

    private static ulong Backlog(Subscription sub)
    {
        ulong from = Math.Max(sub.From, sub.ReplayThrough);
        ulong end = sub.Ring.Range.End;
        return end > from ? end - from : 0;
    }

    private Outgoing? NextOutput()
    {
        if (_subs.Count == 0)
        {
            return null;
        }

        var subs = _subs.ToArray();
        for (int i = 0; i < subs.Length; i++)
        {
            int next = (_nextSub + i) % subs.Length;
            var (sid, sub) = subs[next];
            var (start, end) = sub.Ring.Range;
            if (sub.Reset || sub.From < start || sub.From > end)
            {
                return Reset(sid, sub, next);
            }

            if (sub.From == end)
            {
                continue;
            }

            var chunk = sub.Ring.Read(sub.From, OutputChunk);
            if (chunk.Reset)
            {
                return Reset(sid, sub, next);
            }

            sub.From += (ulong)chunk.Data.Length;
            _nextSub = next + 1;
            return new(OutputFrame.Encode(sid, chunk.From, chunk.Data), Binary: true);
        }

        return null;
    }

    private Outgoing Reset(Guid sid, Subscription sub, int next)
    {
        var (start, end) = sub.Ring.ReplayRange();
        sub.From = start;
        sub.ReplayThrough = end;
        sub.Reset = false;
        _nextSub = next + 1;
        return new(Encode(new { t = "reset", sid, from = start }), Binary: false);
    }

    private void Wake()
    {
        if (_wake.CurrentCount == 0)
        {
            _wake.Release();
        }
    }

    private static byte[] Encode(object message) => JsonSerializer.SerializeToUtf8Bytes(message, WireJson.Options);

    private sealed class Subscription(ByteRing ring, ulong from, ulong replayThrough)
    {
        public ByteRing Ring { get; } = ring;
        public ulong From { get; set; } = from;
        public ulong ReplayThrough { get; set; } = replayThrough;
        // A future offset was invalid at subscribe time, even if output catches up before the writer runs.
        public bool Reset { get; set; } = from > replayThrough;
    }

    private readonly record struct Outgoing(byte[] Data, bool Binary, bool Sensitive = false, bool Final = false,
        IEnumerable<ReadOnlyMemory<byte>>? Pages = null);
}
