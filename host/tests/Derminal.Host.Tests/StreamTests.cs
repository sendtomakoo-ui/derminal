using System.Net;
using System.Net.WebSockets;
using System.Text.Json;
using System.Threading.Channels;

namespace Derminal.Host.Tests;

public sealed class StreamTests
{
    [Fact]
    public async Task FullRingCanGrowBetweenResetAndFirstFrame()
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var ring = new ByteRing(8);
        ring.Append("0123456789"u8);
        var socket = new CaptureSocket(() => ring.Append("A"u8));
        await using var wire = new WireConnection(socket, IPAddress.Loopback, true, timeout.Token);
        wire.Subscribe(Guid.NewGuid(), ring, 0);

        var reset = await socket.NextAsync(timeout.Token);
        Assert.Equal("reset", JsonElement.Parse(reset).Text("t"));
        var frame = await socket.NextAsync(timeout.Token);
        Assert.True(OutputFrame.TryDecode(frame, out _, out ulong offset, out var data), "Received a second reset instead of output.");
        Assert.Equal(JsonElement.Parse(reset).Field("from").GetUInt64(), offset);
        Assert.Equal("456789A"u8.ToArray(), data.ToArray());
    }

    [Fact]
    public async Task ReplaySkipsPartialUtf8AndAdvertisesFirstFrameOffset()
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var ring = new ByteRing(8);
        ring.Append("x\U0001F600abcde"u8);
        var socket = new CaptureSocket();
        await using var wire = new WireConnection(socket, IPAddress.Loopback, true, timeout.Token);
        wire.Subscribe(Guid.NewGuid(), ring, 0);

        var reset = JsonElement.Parse(await socket.NextAsync(timeout.Token));
        Assert.Equal(5UL, reset.Field("from").GetUInt64());
        var frame = await socket.NextAsync(timeout.Token);
        Assert.True(OutputFrame.TryDecode(frame, out _, out ulong offset, out var data));
        Assert.Equal(5UL, offset);
        Assert.Equal("abcde"u8.ToArray(), data.ToArray());
        // A valid resume can continue a split character in the client's existing decoder.
        Assert.Equal(2UL, ring.Read(2, 1).From);
    }

    [Theory]
    [InlineData(1, false)]
    [InlineData(2, true)]
    public async Task FlowLimitResetsOnlyLargestBacklogsNeeded(int mediumMiB, bool resetMedium)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        const int mib = 1024 * 1024;
        var quiet = new ByteRing(8);
        var medium = new ByteRing(mediumMiB * mib);
        var noisy = new ByteRing(2 * mib + 1);
        // Append in the writer's first send, so it sees all three backlogs together.
        var socket = new CaptureSocket(() =>
        {
            quiet.Append("ok"u8);
            medium.Append(new byte[mediumMiB * mib]);
            noisy.Append(new byte[2 * mib + 1]);
        });
        await using var wire = new WireConnection(socket, IPAddress.Loopback, true, timeout.Token);
        Guid quietId = Guid.NewGuid(), mediumId = Guid.NewGuid(), noisyId = Guid.NewGuid();
        wire.Subscribe(quietId, quiet, 0);
        wire.Subscribe(mediumId, medium, 0);
        wire.Subscribe(noisyId, noisy, 0);
        wire.Send(new { t = "start" });
        await socket.NextAsync(timeout.Token);

        var frame = await socket.NextAsync(timeout.Token);
        Assert.True(OutputFrame.TryDecode(frame, out Guid sid, out _, out var data), "Quiet terminal was reset.");
        Assert.Equal(quietId, sid);
        Assert.Equal("ok"u8.ToArray(), data.ToArray());
        var second = await socket.NextAsync(timeout.Token);
        if (resetMedium)
        {
            Assert.Equal(mediumId, JsonElement.Parse(second).Field("sid").GetGuid());
        }
        else
        {
            Assert.True(OutputFrame.TryDecode(second, out sid, out _, out _));
            Assert.Equal(mediumId, sid);
        }

        var reset = JsonElement.Parse(await socket.NextAsync(timeout.Token));
        Assert.Equal("reset", reset.Text("t"));
        Assert.Equal(noisyId, reset.Field("sid").GetGuid());
    }

    [Fact]
    public async Task QueuedInputDistinguishesExitFromLostControl()
    {
        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        await using var pty = ConPty.Start(cmd, $"\"{cmd}\" /d /q /c \"set /p reply= <CONIN$\"", Path.GetTempPath(),
            ClaudeCommand.EnvironmentBlock(Guid.NewGuid(), 0, []), 80, 24, static (_, _) => { });
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        var rejected = await pty.WriteAsync(Guid.NewGuid(), [], static () => false).WaitAsync(timeout.Token);
        Assert.Equal("not_controller", rejected.Error);
        Assert.False(rejected.Written);
        var accepted = await pty.WriteAsync(Guid.NewGuid(), "done\r"u8.ToArray(), static () => true).WaitAsync(timeout.Token);
        Assert.Null(accepted.Error);
        Assert.True(accepted.Written);
        await pty.Exited.WaitAsync(timeout.Token);
        var exited = await pty.WriteAsync(Guid.NewGuid(), [], static () => false).WaitAsync(timeout.Token);
        Assert.Equal("not_running", exited.Error);
        Assert.False(exited.Written);
    }

    private sealed class CaptureSocket(Action? onFirstSend = null) : WebSocket
    {
        private readonly Channel<byte[]> _sent = Channel.CreateUnbounded<byte[]>();
        public ValueTask<byte[]> NextAsync(CancellationToken cancellation) => _sent.Reader.ReadAsync(cancellation);

        public override Task SendAsync(ArraySegment<byte> buffer, WebSocketMessageType messageType, bool endOfMessage,
            CancellationToken cancellationToken)
        {
            _sent.Writer.TryWrite(buffer.ToArray());
            onFirstSend?.Invoke();
            onFirstSend = null;
            return Task.CompletedTask;
        }

        public override WebSocketState State => WebSocketState.Open;
        public override WebSocketCloseStatus? CloseStatus => null;
        public override string? CloseStatusDescription => null;
        public override string? SubProtocol => null;
        public override void Abort() { }
        public override void Dispose() { }
        public override Task CloseAsync(WebSocketCloseStatus closeStatus, string? statusDescription, CancellationToken cancellationToken) => throw new NotSupportedException();
        public override Task CloseOutputAsync(WebSocketCloseStatus closeStatus, string? statusDescription, CancellationToken cancellationToken) => throw new NotSupportedException();
        public override Task<WebSocketReceiveResult> ReceiveAsync(ArraySegment<byte> buffer, CancellationToken cancellationToken) => throw new NotSupportedException();
    }
}
