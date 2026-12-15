using System.Collections.Concurrent;
using System.Diagnostics.Tracing;
using System.Globalization;
using System.Net;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;

namespace Derminal.Host.Tests;

public sealed class WssIntegrationTests
{
    [Fact]
    public async Task PinnedWssEnforcesPairingExpiryHmacThrottleAndRevocation()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var offer = await host.OfferAsync(desktop);
        byte[] wrongPin = offer.Fingerprint.ToArray();
        wrongPin[0] ^= 1;
        using var unpinned = TestPeer.Create(host.Cancellation, wrongPin);
        await Assert.ThrowsAsync<WebSocketException>(() => unpinned.ConnectAsync(offer.Uri));
        Assert.True(unpinned.CheckedPin);

        var paired = await host.PairAsync(desktop, offer, readOnly: false);
        await host.ExpectPairRejectionAsync(offer);
        host.Clock.Advance(TimeSpan.FromMinutes(1));
        var stale = await host.OfferAsync(desktop);
        host.Clock.Advance(TimeSpan.FromMinutes(5));
        await host.ExpectPairRejectionAsync(stale);
        host.Clock.Advance(TimeSpan.FromMinutes(1));

        using var authorized = await host.AuthenticateAsync(paired);
        for (int attempt = 0; attempt < 5; attempt++)
        {
            using var wrong = await host.OpenPhoneAsync(offer);
            var challenge = await wrong.ExpectAsync("hello");
            byte[] wrongSecret = paired.Secret.ToArray();
            wrongSecret[0] ^= 1;
            string mac = Mac(wrongSecret, paired.DeviceId, challenge.Text("nonce")!);
            await wrong.SendAsync(new { t = "auth", deviceId = paired.DeviceId, mac });
            await wrong.ExpectAsync("auth_fail");
        }

        using var rateLimited = TestPeer.Create(host.Cancellation, offer.Fingerprint);
        await Assert.ThrowsAsync<WebSocketException>(() => rateLimited.ConnectAsync(offer.Uri));
        Assert.Equal(HttpStatusCode.TooManyRequests, rateLimited.StatusCode);

        await desktop.SendAsync(new { t = "revoke", deviceId = paired.DeviceId });
        await authorized.ExpectAsync("revoked");
        await authorized.ExpectClosedAsync();
        await desktop.ExpectAsync("devices", msg => !msg.Field("items").EnumerateArray()
            .Any(item => item.Text("deviceId") == paired.DeviceId));
    }

    [Fact]
    public async Task WssEnforcesControlAndDedupesRealPtyInputAcrossRingReplay()
    {
        const int scrollbackBytes = 32;
        await using var host = await TestHost.StartAsync(CmdReader);
        using var desktop = await host.DesktopAsync();
        await desktop.SendAsync(new { t = "settings_set", approvedDirs = new[] { host.DirectoryPath }, scrollbackBytes });
        var settings = await desktop.ExpectAsync("settings", msg => msg.Field("scrollbackBytes").GetInt32() == scrollbackBytes);
        Assert.Equal("127.0.0.1", settings.Text("remoteAddress"));
        Assert.Single(settings.Field("approvedDirs").EnumerateArray());
        var offer = await host.OfferAsync(desktop);
        var paired = await host.PairAsync(desktop, offer, readOnly: true);
        using var peer = await host.AuthenticateAsync(paired);
        Assert.Single(peer.Auth.Field("approvedDirs").EnumerateArray());

        await desktop.SendAsync(new { t = "settings_set", approvedDirs = Array.Empty<string>() });
        var limitedSettings = await peer.ExpectAsync("settings");
        Assert.Empty(limitedSettings.Field("approvedDirs").EnumerateArray());
        Assert.Equal(JsonValueKind.Undefined, limitedSettings.Field("startup").ValueKind);
        await peer.SendAsync(new { t = "settings_get" });
        Assert.Equal("local_only", (await peer.ExpectAsync("error")).Text("reason"));
        await peer.SendAsync(new { t = "stop_host" });
        Assert.Equal("local_only", (await peer.ExpectAsync("error")).Text("reason"));

        string createId = Guid.NewGuid().ToString("D");
        await desktop.SendAsync(new { t = "create", id = createId, cwd = host.DirectoryPath });
        var created = await desktop.ExpectAsync("created", msg => msg.Text("id") == createId);
        string sid = created.Text("sid")!;
        const ulong requestedOffset = 1;
        using (var filled = CancellationTokenSource.CreateLinkedTokenSource(host.Cancellation))
        {
            filled.CancelAfter(TimeSpan.FromSeconds(8));
            // Wait until the output buffer no longer contains the requested byte.
            while (true)
            {
                await desktop.SendAsync(new { t = "list" });
                var sessions = await desktop.ExpectAsync("sessions").WaitAsync(filled.Token);
                var item = Assert.Single(sessions.Field("items").EnumerateArray());
                Assert.Equal(sid, item.Text("sid"));
                Assert.True(HookStatus.IsLive(item.Text("status") ?? string.Empty), "Console fixture exited before it filled its ring.");
                if (item.Field("offset").GetUInt64() > (ulong)scrollbackBytes + requestedOffset)
                {
                    break;
                }

                await Task.Delay(25, filled.Token);
            }
        }

        var input = Guid.NewGuid();
        await peer.SendAsync(new { t = "input", sid, id = input, data = "x" });
        Assert.Equal("not_controller", (await peer.ExpectAsync("nack")).Text("reason"));
        await peer.SendAsync(new { t = "take_control", sid });
        Assert.Equal("read_only", (await peer.ExpectAsync("error")).Text("reason"));

        await desktop.SendAsync(new { t = "set_readonly", deviceId = paired.DeviceId, value = false });
        Assert.False((await peer.ExpectAsync("auth_ok")).Field("readOnly").GetBoolean());
        await peer.SendAsync(new { t = "take_control", sid });
        await peer.ExpectAsync("session_update", msg => msg.Field("item").Text("controller") == paired.DeviceId);
        await desktop.SendAsync(new { t = "input", sid, id = Guid.NewGuid(), data = "x" });
        Assert.Equal("not_controller", (await desktop.ExpectAsync("nack")).Text("reason"));

        await peer.SendAsync(new { t = "subscribe", sid, from = requestedOffset });
        var reset = await peer.ExpectAsync("reset");
        Assert.Equal(sid, reset.Text("sid"));
        Assert.True(reset.Field("from").GetUInt64() > requestedOffset);

        var append = new { t = "input", sid, id = input, data = "x\r" };
        await peer.SendAsync(append);
        Assert.Equal(input, (await peer.ExpectAsync("ack")).Field("id").GetGuid());
        await peer.SendAsync(append);
        Assert.Equal(input, (await peer.ExpectAsync("ack")).Field("id").GetGuid());
        await peer.SendAsync(new { t = "input", sid, id = Guid.NewGuid(), data = "z\r" });
        await peer.ExpectAsync("ack");
        using var flushed = CancellationTokenSource.CreateLinkedTokenSource(host.Cancellation);
        flushed.CancelAfter(TimeSpan.FromSeconds(8));
        while (!File.Exists(Path.Combine(host.DirectoryPath, "input.done")))
        {
            await Task.Delay(25, flushed.Token);
        }

        Assert.Equal("hit", Assert.Single(await File.ReadAllLinesAsync(Path.Combine(host.DirectoryPath, "input.txt"), flushed.Token)));

        await desktop.SendAsync(new { t = "close", sid, force = true });
        await desktop.ExpectAsync("session_removed", msg => msg.Text("sid") == sid);
        await desktop.SendAsync(new { t = "stop_host" });
        await host.ShutdownRequested.WaitAsync(host.Cancellation);
    }

    [Fact]
    public async Task LocalClientsCanDistinguishTheirSocketControlLeases()
    {
        await using var host = await TestHost.StartAsync(CmdReader);
        using var first = await host.DesktopAsync();
        using var second = await host.DesktopAsync();
        Assert.True(first.Auth.Uuid("connectionId", out Guid firstId));
        Assert.True(second.Auth.Uuid("connectionId", out Guid secondId));
        Assert.NotEqual(firstId, secondId);

        await first.SendAsync(new { t = "create", id = "lease-fixture", cwd = host.DirectoryPath });
        string sid = (await first.ExpectAsync("created")).Text("sid")!;
        await second.SendAsync(new { t = "list" });
        var sessions = await second.ExpectAsync("sessions");
        var listed = Assert.Single(sessions.Field("items").EnumerateArray());
        Assert.Equal(sid, listed.Text("sid"));
        Assert.Equal("local", listed.Text("controller"));
        Assert.Equal(firstId, listed.Field("controllerConnectionId").GetGuid());

        await second.SendAsync(new { t = "take_control", sid });
        var transferred = (await first.ExpectAsync("session_update")).Field("item");
        Assert.Equal("local", transferred.Text("controller"));
        Assert.Equal(secondId, transferred.Field("controllerConnectionId").GetGuid());

        second.Dispose();
        var released = (await first.ExpectAsync("session_update")).Field("item");
        Assert.Equal(JsonValueKind.Undefined, released.Field("controller").ValueKind);
        Assert.Equal(JsonValueKind.Undefined, released.Field("controllerConnectionId").ValueKind);
    }

    [Theory]
    [InlineData(17, "error", "Claude Code exited unexpectedly. Check the terminal output for details.")]
    [InlineData(0, "completed", null)]
    public async Task TerminalExitPublishesFinalOffsetAndRetainsOutput(int code, string status, string? reason)
    {
        const string marker = "exit-fixture-output";
        await using var host = await TestHost.StartAsync(_ =>
        {
            string executable = Path.Combine(Environment.SystemDirectory, "cmd.exe");
            return (executable, FormattableString.Invariant($"\"{executable}\" /D /Q /C \"echo {marker}& exit /B {code}\""));
        });
        using var desktop = await host.DesktopAsync();
        string id = Guid.NewGuid().ToString("D");
        await desktop.SendAsync(new { t = "create", id, cwd = host.DirectoryPath, title = id });
        var update = await desktop.ExpectAsync("session_update", msg =>
            msg.Field("item").Text("title") == id && !HookStatus.IsLive(msg.Field("item").Text("status")!));
        var item = update.Field("item");
        Assert.Equal(status, item.Text("status"));
        Assert.Equal(code, item.Field("exitCode").GetInt32());
        string sid = item.Text("sid")!;
        ulong finalOffset = item.Field("offset").GetUInt64();

        // A fresh subscription after the exit must still replay the real terminal bytes.
        await desktop.SendAsync(new { t = "subscribe", sid, from = 0 });
        using var output = new MemoryStream();
        do
        {
            var frame = await desktop.ReceiveAsync();
            Assert.NotEqual(WebSocketMessageType.Close, frame.Type);
            if (frame.Type != WebSocketMessageType.Binary)
            {
                continue;
            }

            Assert.True(OutputFrame.TryDecode(frame.Bytes, out Guid frameSid, out ulong offset, out var bytes));
            Assert.Equal(Guid.Parse(sid), frameSid);
            Assert.Equal((ulong)output.Length, offset);
            output.Write(bytes);
        }
        while ((ulong)output.Length < finalOffset ||
            !Encoding.UTF8.GetString(output.GetBuffer(), 0, (int)output.Length).Contains(marker, StringComparison.Ordinal));

        await desktop.SendAsync(new { t = "list" });
        var sessions = await desktop.ExpectAsync("sessions");
        var listed = Assert.Single(sessions.Field("items").EnumerateArray());
        Assert.Equal(finalOffset, listed.Field("offset").GetUInt64());
        Assert.Equal(finalOffset, (ulong)output.Length);
        if (reason is null)
        {
            Assert.Equal(JsonValueKind.Undefined, item.Field("reason").ValueKind);
            Assert.Equal(JsonValueKind.Undefined, listed.Field("reason").ValueKind);
        }
        else
        {
            Assert.Equal(reason, item.Text("reason"));
            Assert.Equal(reason, listed.Text("reason"));
        }

        await desktop.SendAsync(new { t = "input", sid, id = Guid.NewGuid(), data = "x" });
        Assert.Equal("not_running", (await desktop.ExpectAsync("nack")).Text("reason"));
    }

    private static (string Executable, string CommandLine) CmdReader(string cwd)
    {
        string executable = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        string fixture = """
            @echo off
            for /L %%i in (1,1,16) do @echo 0123456789abcdefghijklmnopqrstuv
            :read
            set "line="
            set /p "line="
            if errorlevel 1 exit /b 0
            if "%line%"=="x" echo hit>>input.txt
            if "%line%"=="z" echo done>input.done
            goto read
            """;
        File.WriteAllText(Path.Combine(cwd, "fixture.cmd"), fixture.ReplaceLineEndings(), Encoding.ASCII);
        // Use the attached console even if the test runner redirects standard input or output.
        return (executable, $"\"{executable}\" /D /Q /S /C \"call .\\fixture.cmd <CONIN$ >CONOUT$ 2>CONOUT$\"");
    }

    private static string Mac(byte[] secret, string deviceId, string nonce) =>
        Convert.ToHexString(HMACSHA256.HashData(secret, Encoding.UTF8.GetBytes($"derminal-auth-v1|{deviceId}|{nonce}")));

    private sealed class TestHost : IAsyncDisposable
    {
        private readonly TlsFailures _tls = new();
        private readonly CancellationTokenSource _lifetime = new(TimeSpan.FromSeconds(40));
        private readonly DirectoryInfo _directory = Directory.CreateTempSubdirectory("derminal-wss-");
        private readonly HostStore _store;
        private readonly SessionManager _sessions;
        private readonly HostProtocol _protocol;
        private readonly HostServer _server;
        private readonly X509Certificate2 _certificate;
        private readonly byte[] _token = HostAuth.NewToken();
        private readonly TaskCompletionSource _shutdown = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly WebApplication _local;
        private Task _remote = Task.CompletedTask;

        private TestHost(Func<string, (string Executable, string CommandLine)>? terminalCommand)
        {
            _store = new(Path.Combine(DirectoryPath, "derminal.db"));
            var log = new HostLog(DirectoryPath);
            _sessions = new(_store, log, terminalCommand?.Invoke(DirectoryPath));
            string certPath = Path.Combine(DirectoryPath, "cert.pfx.dpapi");
            using var generated = HostFiles.LoadCertificate(certPath);
            _certificate = HostFiles.LoadCertificate(certPath);
            Assert.Equal(generated.GetCertHash(HashAlgorithmName.SHA256), _certificate.GetCertHash(HashAlgorithmName.SHA256));
            _protocol = new(_store, _sessions, log, _token, _certificate.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant(),
                shutdown: () => _shutdown.TrySetResult(), clock: Clock);
            _server = new(_protocol, _sessions, log, _token, testRemoteEndpoint: new(IPAddress.Loopback, 0));
            _local = _server.Local();
        }

        public TestClock Clock { get; } = new();
        public string DirectoryPath => _directory.FullName;
        public CancellationToken Cancellation => _lifetime.Token;
        public Task ShutdownRequested => _shutdown.Task;

        public static async Task<TestHost> StartAsync(Func<string, (string Executable, string CommandLine)>? terminalCommand = null)
        {
            var host = new TestHost(terminalCommand);
            try
            {
                await host._local.StartAsync(host.Cancellation);
                host._remote = host._server.RemoteLoopAsync(host._certificate, host.Cancellation);
                return host;
            }
            catch
            {
                await host.DisposeAsync();
                throw;
            }
        }

        public async Task<TestPeer> DesktopAsync()
        {
            var desktop = TestPeer.Create(Cancellation);
            var localUri = new UriBuilder(_local.Urls.Single()) { Scheme = "ws", Path = "/v1" }.Uri;
            await desktop.ConnectAsync(localUri);
            await desktop.SendAsync(new { t = "local_auth", token = Encoding.ASCII.GetString(_token) });
            desktop.Auth = await desktop.ExpectAsync("auth_ok");
            Assert.Equal("local", desktop.Auth.Text("deviceId"));
            await desktop.SendAsync(new { t = "settings_get" });
            await desktop.ExpectAsync("settings", msg => msg.Text("remoteAddress") is not null);
            return desktop;
        }

        public async Task<Offer> OfferAsync(TestPeer desktop)
        {
            await desktop.SendAsync(new { t = "pair_offer" });
            var reply = await desktop.ExpectAsync("pair_offer");
            var query = new Uri(reply.Text("uri")!).Query[1..].Split('&')
                .Select(static pair => pair.Split('=', 2)).ToDictionary(static parts => parts[0], static parts => parts[1], StringComparer.Ordinal);
            byte[] pin = Convert.FromHexString(query["fp"]);
            Assert.Equal(_certificate.GetCertHash(HashAlgorithmName.SHA256), pin);
            var remoteUri = new UriBuilder("wss", query["h"], int.Parse(query["p"], CultureInfo.InvariantCulture), "/v1").Uri;
            Assert.True(remoteUri.IsLoopback);
            return new(remoteUri, pin, query["c"]);
        }

        public async Task<Paired> PairAsync(TestPeer desktop, Offer offer, bool readOnly)
        {
            using var phone = await OpenPhoneAsync(offer);
            await phone.ExpectAsync("hello");
            byte[] secret = RandomNumberGenerator.GetBytes(32);
            await phone.SendAsync(new { t = "pair_request", offer.Code, deviceName = "fixture", platform = "test", secret = Convert.ToBase64String(secret) });
            var pending = await desktop.ExpectAsync("pair_pending");
            string requestId = pending.Text("requestId")!;
            await desktop.SendAsync(new { t = "pair_decide", requestId, approve = true, readOnly });
            var result = await phone.ExpectAsync("pair_result");
            Assert.True(result.Field("ok").GetBoolean());
            Assert.Equal(readOnly, result.Field("readOnly").GetBoolean());
            await desktop.ExpectAsync("pair_closed", msg => msg.Text("requestId") == requestId);
            return new(offer, result.Text("deviceId")!, secret, readOnly);
        }

        public async Task ExpectPairRejectionAsync(Offer offer)
        {
            using var phone = await OpenPhoneAsync(offer);
            await phone.ExpectAsync("hello");
            await phone.SendAsync(new { t = "pair_request", offer.Code, deviceName = "fixture", platform = "test", secret = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)) });
            Assert.False((await phone.ExpectAsync("pair_result")).Field("ok").GetBoolean());
        }

        public async Task<TestPeer> OpenPhoneAsync(Offer offer)
        {
            var peer = TestPeer.Create(Cancellation, offer.Fingerprint);
            try
            {
                await peer.ConnectAsync(offer.Uri);
                return peer;
            }
            catch (WebSocketException ex)
            {
                peer.Dispose();
                throw new InvalidOperationException($"TLS handshake: {string.Join("; ", _tls.Messages)}", ex);
            }
        }

        public async Task<TestPeer> AuthenticateAsync(Paired paired)
        {
            var peer = await OpenPhoneAsync(paired.Offer);
            var challenge = await peer.ExpectAsync("hello");
            string mac = Mac(paired.Secret, paired.DeviceId, challenge.Text("nonce")!);
            await peer.SendAsync(new { t = "auth", paired.DeviceId, mac });
            peer.Auth = await peer.ExpectAsync("auth_ok");
            Assert.Equal(paired.DeviceId, peer.Auth.Text("deviceId"));
            Assert.Equal(paired.ReadOnly, peer.Auth.Field("readOnly").GetBoolean());
            return peer;
        }

        public async ValueTask DisposeAsync()
        {
            _protocol.CloseAll();
            await _lifetime.CancelAsync();
            await Task.WhenAll(_remote, HostServer.StopAsync(_local), _sessions.StopAsync());
            _certificate.Dispose();
            _tls.Dispose();
            _lifetime.Dispose();
            _store.Dispose();
            _directory.Delete(recursive: true);
        }
    }

    private sealed record Offer(Uri Uri, byte[] Fingerprint, string Code);
    private sealed record Paired(Offer Offer, string DeviceId, byte[] Secret, bool ReadOnly);

    private sealed class TestClock : TimeProvider
    {
        private long _ticks = DateTimeOffset.UtcNow.UtcTicks;
        public override DateTimeOffset GetUtcNow() => new(Interlocked.Read(ref _ticks), TimeSpan.Zero);
        public void Advance(TimeSpan interval) => Interlocked.Add(ref _ticks, interval.Ticks);
    }

    private sealed class TlsFailures : EventListener
    {
        public ConcurrentQueue<string> Messages { get; } = new();

        protected override void OnEventSourceCreated(EventSource eventSource)
        {
            if (eventSource.Name == "System.Net.Security")
            {
                EnableEvents(eventSource, EventLevel.Verbose);
            }
        }

        protected override void OnEventWritten(EventWrittenEventArgs eventData)
        {
            if (eventData.EventName == "HandshakeFailed" && eventData.Payload is { Count: > 2 } payload &&
                payload[0] is true && payload[2] is string message)
            {
                Messages.Enqueue(message);
            }
        }
    }

    private sealed class TestPeer(CancellationToken cancellation) : IDisposable
    {
        private readonly ClientWebSocket _socket = new();
        public HttpStatusCode StatusCode => _socket.HttpStatusCode;
        public JsonElement Auth { get; set; }
        public bool CheckedPin { get; private set; }

        public static TestPeer Create(CancellationToken cancellation, byte[]? pin = null)
        {
            var peer = new TestPeer(cancellation);
            peer._socket.Options.Proxy = new WebProxy();
            peer._socket.Options.CollectHttpResponseDetails = true;
            if (pin is not null)
            {
                peer._socket.Options.RemoteCertificateValidationCallback = (_, certificate, _, _) =>
                {
                    peer.CheckedPin = certificate is not null;
                    return certificate is not null && CryptographicOperations.FixedTimeEquals(pin, SHA256.HashData(certificate.GetRawCertData()));
                };
            }

            return peer;
        }

        public Task ConnectAsync(Uri uri) => _socket.ConnectAsync(uri, cancellation);
        public ValueTask SendAsync(object value) => _socket.SendAsync(JsonSerializer.SerializeToUtf8Bytes(value, WireJson.Options).AsMemory(),
            WebSocketMessageType.Text, endOfMessage: true, cancellation);

        public async Task<JsonElement> ExpectAsync(string type, Func<JsonElement, bool>? match = null)
        {
            while (true)
            {
                var frame = await ReceiveAsync();
                Assert.NotEqual(WebSocketMessageType.Close, frame.Type);
                if (frame.Type != WebSocketMessageType.Text)
                {
                    continue;
                }

                using var doc = JsonDocument.Parse(frame.Bytes);
                var body = doc.RootElement;
                string? actual = body.Text("t");
                if (actual == type && (match is null || match(body)))
                {
                    return body.Clone();
                }

                Assert.False(actual is "error" or "nack" or "auth_fail", $"Expected {type}; received {actual}: {body.Text("reason")}.");
            }
        }

        public async Task ExpectClosedAsync()
        {
            try
            {
                Assert.Equal(WebSocketMessageType.Close, (await ReceiveAsync()).Type);
            }
            catch (WebSocketException ex) when (ex.WebSocketErrorCode == WebSocketError.ConnectionClosedPrematurely)
            {
                Assert.Equal(WebSocketState.Aborted, _socket.State);
            }
        }

        public async Task<(WebSocketMessageType Type, byte[] Bytes)> ReceiveAsync()
        {
            using var body = new MemoryStream();
            byte[] chunk = new byte[8192];
            ValueWebSocketReceiveResult result;
            do
            {
                result = await _socket.ReceiveAsync(chunk.AsMemory(), cancellation);
                body.Write(chunk, 0, result.Count);
            }
            while (!result.EndOfMessage);
            return (result.MessageType, body.ToArray());
        }

        public void Dispose() => _socket.Dispose();
    }
}

