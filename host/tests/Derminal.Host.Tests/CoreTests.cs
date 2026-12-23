using System.Collections;
using System.Collections.Concurrent;
using System.IO.Pipes;
using System.Net;
using System.Net.WebSockets;
using System.Reflection;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Derminal.Host.Tests;

public sealed class CoreTests
{
    private static readonly Guid SessionId = Guid.Parse("00112233-4455-6677-8899-aabbccddeeff");

    private static SessionItem SavedSession() => new(SessionId, Guid.NewGuid(), "original", @"C:\fixture", "test", true,
        "resumed", "completed", DateTimeOffset.UnixEpoch, DateTimeOffset.UnixEpoch, 0, null, null, null, 120, 30, 0);

    [Fact]
    public void StoreMigratesLegacySessionsWithoutLosingMetadataOrIndexes()
    {
        var directory = Directory.CreateTempSubdirectory("derminal-store-");
        try
        {
            string path = Path.Combine(directory.FullName, "legacy.db");
            using var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = path, Pooling = false }.ToString());
            db.Open();
            var original = SavedSession();
            using var sql = db.CreateCommand();
            sql.CommandText = """
                CREATE TABLE sessions (sid TEXT PRIMARY KEY, claude_session_id TEXT NOT NULL, metadata TEXT NOT NULL);
                CREATE INDEX IX_sessions_claude ON sessions(claude_session_id);
                CREATE INDEX IX_fixture ON sessions(metadata) WHERE metadata <> '';
                INSERT INTO sessions VALUES ($sid, $claude, $metadata);
                """;
            sql.Parameters.AddWithValue("$sid", original.Sid);
            sql.Parameters.AddWithValue("$claude", original.ClaudeSessionId);
            sql.Parameters.AddWithValue("$metadata", JsonSerializer.Serialize(original, WireJson.Options));
            sql.ExecuteNonQuery();

            using var store = new HostStore(path);
            Assert.Equal(original, Assert.Single(store.Sessions()));
            sql.CommandText = "SELECT count(*) FROM pragma_index_list('sessions') WHERE name IN ('IX_sessions_claude','IX_fixture')";
            Assert.Equal(2L, sql.ExecuteScalar());
            sql.CommandText = "SELECT [notnull] FROM pragma_table_info('sessions') WHERE name='claude_session_id'";
            Assert.Equal(0L, sql.ExecuteScalar());

            var shell = original with { Sid = Guid.NewGuid(), Kind = "powershell", ClaudeSessionId = null };
            store.Save(shell);
            sql.CommandText = "SELECT count(*) FROM sessions WHERE claude_session_id IS NULL";
            Assert.Equal(1L, sql.ExecuteScalar());
            using var reopened = new HostStore(path);
            Assert.Contains(shell, reopened.Sessions());
            Assert.Contains(original, reopened.Sessions());
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    [Fact]
    public void DiscoveryRejectsRegistrationOlderThanCurrentProcessWithSamePid()
    {
        var home = Directory.CreateTempSubdirectory("derminal-stale-");
        try
        {
            int pid = Environment.ProcessId;
            string path = Path.Combine(home.CreateSubdirectory("sessions").FullName, $"{pid}.json");
            File.WriteAllText(path, JsonSerializer.Serialize(new { pid, sessionId = SessionId, cwd = home.FullName }));
            File.SetLastWriteTimeUtc(path, DateTime.UnixEpoch);
            var discovery = new ClaudeDiscovery(home.FullName);
            Assert.False(discovery.IsSessionLive(SessionId));
            Assert.Empty(discovery.Discover([]).Live);
        }
        finally
        {
            home.Delete(recursive: true);
        }
    }

    [Fact]
    public void OnlyNativeClaudeOrNodeWithCurrentRegistrationCountsAsClaude()
    {
        var home = Directory.CreateTempSubdirectory("derminal-node-");
        try
        {
            const int pid = 1234;
            var discovery = new ClaudeDiscovery(home.FullName);
            var started = DateTimeOffset.UtcNow.AddMinutes(-1);
            Assert.True(ClaudeMonitor.IsClaude("Claude", pid, started, discovery));
            Assert.False(ClaudeMonitor.IsClaude("node", pid, started, discovery));
            string path = Path.Combine(home.CreateSubdirectory("sessions").FullName, "1234.json");
            File.WriteAllText(path, JsonSerializer.Serialize(new { pid, sessionId = SessionId, cwd = home.FullName }));
            Assert.True(ClaudeMonitor.IsClaude("node", pid, started, discovery));
            Assert.False(ClaudeMonitor.IsClaude("node", pid, started.AddHours(1), discovery));
            Assert.False(ClaudeMonitor.IsClaude("claude-helper", pid, started, discovery));
        }
        finally
        {
            home.Delete(recursive: true);
        }
    }

    [Fact]
    public void PowerShellLaunchQuotesLiteralPathsAndLoadsTheProfile()
    {
        string exe = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
        var command = ClaudeCommand.PowerShellArguments(@"C:\O'Brien & Sons\Claude Code\claude.cmd");
        Assert.Equal(exe, command.Executable);
        Assert.StartsWith($"\"{exe}\" -NoLogo -NoExit -Command \"", command.CommandLine, StringComparison.Ordinal);
        Assert.Contains("function global:claude", command.CommandLine, StringComparison.Ordinal);
        Assert.Contains("& 'C:\\O''Brien & Sons\\Claude Code\\claude.cmd'", command.CommandLine, StringComparison.Ordinal);
        Assert.Equal($"\"{exe}\" -NoLogo -NoExit -Command \"claude\"", ClaudeCommand.PowerShellArguments(null).CommandLine);
    }

    [Theory]
    [InlineData('\u2018')]
    [InlineData('\u2019')]
    [InlineData('\u201A')]
    [InlineData('\u201B')]
    public void PowerShellLaunchDoublesSmartQuotesInPaths(char quote)
    {
        var command = ClaudeCommand.PowerShellArguments($@"C:\O{quote}Brien\claude.exe", $@"C:\O{quote}Brien\hooks.json");
        Assert.Contains($"& 'C:\\O{quote}{quote}Brien\\claude.exe' --settings 'C:\\O{quote}{quote}Brien\\hooks.json'", command.CommandLine, StringComparison.Ordinal);
    }

    [Fact]
    public void PowerShellRequiresWriteAccessAndRemoteApprovalForHome()
    {
        using var store = new HostStore(":memory:");
        var sessions = new SessionManager(store, new HostLog(Path.GetTempPath()));
        var client = new ClientIdentity(Guid.NewGuid(), "remote", false, true, "100.64.1.1");
        Assert.Equal("read_only", sessions.CreatePowerShellClaude(client, null, null).Error);
        client.ReadOnly = false;
        Assert.Equal("cwd_not_approved", sessions.CreatePowerShellClaude(client, null, null).Error);
        Assert.Empty(store.Sessions());
    }

    [Fact]
    public async Task SubscribeQueuesSnapshotBeforeRacingRenameAndUnsubscribesOnDispose()
    {
        using var store = new HostStore(":memory:");
        store.Save(SavedSession());
        var sessions = new SessionManager(store, new HostLog(Path.GetTempPath()));
        var client = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
        var messages = new ConcurrentQueue<string>();
        var captured = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var renaming = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var release = new ManualResetEventSlim();
        var timeout = TimeSpan.FromSeconds(5);
        var subscribe = Task.Run(() => sessions.Subscribe(items =>
        {
            captured.SetResult();
            Assert.True(release.Wait(timeout));
            messages.Enqueue(Assert.Single(items).Title);
        }, item => messages.Enqueue(item.Title), _ => messages.Enqueue("removed")));
        await captured.Task.WaitAsync(timeout);
        var rename = Task.Run(() =>
        {
            renaming.SetResult();
            return sessions.SetMetadata(client, SessionId, "rename", JsonSerializer.SerializeToElement("renamed"));
        });
        try
        {
            await renaming.Task.WaitAsync(timeout);
            Assert.NotSame(rename, await Task.WhenAny(rename, Task.Delay(100)));
        }
        finally
        {
            release.Set();
        }

        using (await subscribe.WaitAsync(timeout))
        {
            Assert.Null(await rename.WaitAsync(timeout));
            sessions.SendSnapshot(items => messages.Enqueue(Assert.Single(items).Title));
        }

        Assert.Null(await sessions.CloseAsync(client, SessionId, false));
        Assert.Equal(["original", "renamed", "renamed"], messages.ToArray());
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void OversizedSessionKeepsItsIdentity(bool paged)
    {
        var directory = Directory.CreateTempSubdirectory("derminal-snapshot-");
        try
        {
            var oversized = SavedSession() with { Title = new string('é', 1024), Model = new string('x', 4096) };
            var other = SavedSession() with { Sid = Guid.NewGuid() };
            var seen = new List<Guid>();
            foreach (var page in WireJson.SessionPages([oversized, other], paged, 2048, new HostLog(directory.FullName)))
            {
                Assert.True(page.Length < 2048);
                using var json = JsonDocument.Parse(page);
                foreach (var entry in json.RootElement.Field("items").EnumerateArray())
                {
                    seen.Add(entry.Field("sid").GetGuid());
                    Assert.Equal("completed", entry.Text("status"));
                    Assert.False(string.IsNullOrEmpty(entry.Text("title")));
                }
            }

            Assert.Equal([oversized.Sid, other.Sid], seen);
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    [Fact]
    public void RingRetainsNewestBytesAndSignalsOverwrittenOffset()
    {
        var ring = new ByteRing(6);
        ring.Append("abcde"u8);
        ring.Append("fgh"u8);
        var result = ring.Read(1, 6);
        Assert.True(result.Reset);
        Assert.Equal(2UL, result.From);
        Assert.Equal(8UL, result.End);
        Assert.Equal("cdefgh"u8.ToArray(), result.Data);
    }

    [Fact]
    public void RingPreservesAbsoluteOffsetsAcrossLargeWrites()
    {
        var ring = new ByteRing(4);
        ring.Append("abcd"u8);
        ring.Append("0123456789"u8);
        var result = ring.Read(11, 2);
        Assert.False(result.Reset);
        Assert.Equal(11UL, result.From);
        Assert.Equal(14UL, result.End);
        Assert.Equal("78"u8.ToArray(), result.Data);
    }

    [Fact]
    public void RingTreatsZeroAsReplayAndResetsImpossibleFutureOffset()
    {
        var ring = new ByteRing(3);
        ring.Append("12345"u8);
        Assert.Equal("345"u8.ToArray(), ring.Read(0, 5).Data);
        Assert.True(ring.Read(10, 5).Reset);
        Assert.Equal(2UL, ring.Read(10, 5).From);
        Assert.Empty(ring.Read(5, 5).Data);
    }

    [Fact]
    public async Task SubscriptionResetsFutureOffsetEvenIfOutputCatchesUpBeforeSend()
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        string name = $"derminal-{Guid.NewGuid():N}";
        using var host = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        using var peer = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
        await Task.WhenAll(host.WaitForConnectionAsync(timeout.Token), peer.ConnectAsync(timeout.Token));
        using var client = WebSocket.CreateFromStream(peer, false, null, Timeout.InfiniteTimeSpan);
        await using var wire = new WireConnection(WebSocket.CreateFromStream(host, true, null, Timeout.InfiniteTimeSpan),
            IPAddress.Loopback, true, timeout.Token);
        var ring = new ByteRing(16);
        // Hold the writer until the requested offset becomes reachable.
        lock (typeof(WireConnection).GetField("_gate", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(wire)!)
        {
            wire.Subscribe(SessionId, ring, 2);
            ring.Append("abc"u8);
        }

        byte[] buffer = new byte[256];
        var reset = await client.ReceiveAsync(buffer.AsMemory(), timeout.Token);
        Assert.Equal(WebSocketMessageType.Text, reset.MessageType);
        using var message = JsonDocument.Parse(buffer.AsMemory(0, reset.Count));
        Assert.Equal("reset", message.RootElement.Text("t"));
        Assert.Equal(0UL, message.RootElement.Field("from").GetUInt64());
        var replay = await client.ReceiveAsync(buffer.AsMemory(), timeout.Token);
        Assert.True(OutputFrame.TryDecode(buffer.AsSpan(0, replay.Count), out _, out ulong offset, out var bytes));
        Assert.Equal(0UL, offset);
        Assert.Equal("abc"u8.ToArray(), bytes.ToArray());
    }

    [Fact]
    public void InputIsOnlyWrittenOnceAfterSuccess()
    {
        var dedupe = new InputDedupe();
        Assert.Throws<IOException>((Action)(() => dedupe.Apply(SessionId, () => throw new IOException())));
        int writes = 0;
        dedupe.Apply(SessionId, () => writes++);
        dedupe.Apply(SessionId, () => writes++);
        dedupe.Apply(Guid.NewGuid(), () => writes++);
        Assert.Equal(2, writes);
    }

    [Fact]
    public void InputEvictsOnlyTheOldestSuccessfulIdAtCapacity()
    {
        const int capacity = 4096;
        var dedupe = new InputDedupe();
        int writes = 0;
        var nextOldest = Guid.NewGuid();
        dedupe.Apply(SessionId, () => writes++);
        dedupe.Apply(nextOldest, () => writes++);
        for (int i = 2; i < capacity; i++)
        {
            dedupe.Apply(Guid.NewGuid(), () => writes++);
        }

        Guid incoming = Guid.NewGuid();
        Assert.Throws<IOException>((Action)(() => dedupe.Apply(incoming, () => throw new IOException())));
        dedupe.Apply(SessionId, () => writes++);
        Assert.Equal(capacity, writes);

        dedupe.Apply(incoming, () => writes++);
        dedupe.Apply(incoming, () => writes++);
        dedupe.Apply(nextOldest, () => writes++);
        Assert.Equal(capacity + 1, writes);
        dedupe.Apply(SessionId, () => writes++);
        Assert.Equal(capacity + 2, writes);
    }

    [Fact]
    public void DeviceAuthChecksHmacAndBindsNonceAndDevice()
    {
        byte[] key = Convert.FromHexString("000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F");
        byte[] mac = Convert.FromHexString("6D55CCB0F0D60FAF365BC262094C54659A08418BBD881FCCA2BE200348158060");
        Assert.True(HostAuth.VerifyDevice(key, SessionId.ToString(), "test-nonce", mac));
        Assert.False(HostAuth.VerifyDevice(key, SessionId.ToString(), "other-nonce", mac));
        Assert.False(HostAuth.VerifyDevice(key, Guid.Empty.ToString(), "test-nonce", mac));
        Assert.False(HostAuth.VerifyDevice(key, SessionId.ToString(), "test-nonce", mac.AsSpan(1)));
        mac[^1] ^= 1;
        Assert.False(HostAuth.VerifyDevice(key, SessionId.ToString(), "test-nonce", mac));
    }

    [Fact]
    public void AuthRateLimitBansOnlyTheFailingIpAndExpires()
    {
        var limiter = new AuthFailures();
        var start = DateTimeOffset.UnixEpoch;
        var ip = IPAddress.Parse("100.64.1.32");
        for (int i = 0; i < 4; i++)
        {
            limiter.Fail(ip, start.AddSeconds(i));
        }

        Assert.False(limiter.Blocked(ip, start.AddSeconds(4)));
        limiter.Fail(ip, start.AddSeconds(4));
        Assert.True(limiter.Blocked(ip, start.AddSeconds(303)));
        Assert.False(limiter.Blocked(IPAddress.Parse("100.64.1.33"), start.AddSeconds(303)));
        Assert.False(limiter.Blocked(ip, start.AddSeconds(304)));
    }

    [Fact]
    public void AuthBlockCheckSweepsExpiredAttemptsForOtherIps()
    {
        var limiter = new AuthFailures();
        var start = DateTimeOffset.UnixEpoch;
        var later = start.AddMinutes(4);
        var expiredBan = IPAddress.Parse("192.0.2.1");
        var activeBan = IPAddress.Parse("192.0.2.2");
        var expiredAttempt = IPAddress.Parse("192.0.2.3");
        var recentAttempt = IPAddress.Parse("192.0.2.4");
        for (int i = 0; i < 5; i++)
        {
            limiter.Fail(expiredBan, start);
        }

        for (int i = 0; i < 5; i++)
        {
            limiter.Fail(activeBan, later);
        }

        limiter.Fail(expiredAttempt, later);
        limiter.Fail(recentAttempt, later.AddSeconds(30));
        Assert.True(limiter.Blocked(activeBan, later.AddMinutes(1)));

        // Inspect retention without adding a production API to expose rate-limit state.
        var attempts = Assert.IsAssignableFrom<IDictionary>(typeof(AuthFailures)
            .GetField("_attempts", BindingFlags.Instance | BindingFlags.NonPublic)?.GetValue(limiter));
        var addresses = attempts.Keys.Cast<IPAddress>();
        Assert.DoesNotContain(expiredBan, addresses);
        Assert.DoesNotContain(expiredAttempt, addresses);
        Assert.Contains(activeBan, addresses);
        Assert.Contains(recentAttempt, addresses);
    }

    [Fact]
    public void PairingCodesAreSingleUseAndExpireAtFiveMinutes()
    {
        var codes = new PairingCodes();
        var now = DateTimeOffset.UnixEpoch;
        var first = codes.Issue(now);
        Assert.Matches("^[A-Z2-7]{26}$", first.Code);
        Assert.Equal(now.AddMinutes(5), first.ExpiresAt);
        Assert.True(codes.Burn(first.Code, now.AddMinutes(4)));
        Assert.False(codes.Burn(first.Code, now.AddMinutes(4)));
        var second = codes.Issue(now);
        Assert.False(codes.Burn(second.Code, now.AddMinutes(5)));
        Assert.NotEqual(first.Code, second.Code);
    }

    [Theory]
    [InlineData(@"c:/WORK/Approved/child", true)]
    [InlineData(@"C:\work\approved", true)]
    [InlineData(@"C:\work\approved\child\..", true)]
    [InlineData(@"C:\work\approved\..\private", false)]
    [InlineData(@"C:\work\approved-suffix", false)]
    [InlineData(@"C:work\approved", false)]
    [InlineData(@"\\?\C:\work\approved", false)]
    public void DirectoryAuthorizationIsCaseInsensitiveAndComponentAware(string requested, bool allowed)
    {
        Assert.Equal(allowed, ApprovedDirectory.Contains(@"C:\work\approved\", requested));
    }

    [Theory]
    [InlineData("100.63.255.255", false)]
    [InlineData("100.64.0.0", true)]
    [InlineData("100.127.255.255", true)]
    [InlineData("100.128.0.0", false)]
    [InlineData("192.168.1.1", false)]
    [InlineData("::ffff:100.64.1.1", false)]
    public void TailscaleSelectionRequiresCgnatIpv4(string address, bool selected)
    {
        Assert.Equal(selected, TailscaleAddress.IsTailnet(IPAddress.Parse(address)));
    }

    [Fact]
    public void TailscaleSelectionNeverUsesOtherAdaptersOrDownAdapters()
    {
        Assert.Equal(IPAddress.Parse("100.64.0.3"), TailscaleAddress.Select([
            ("Ethernet", "Ethernet", true, IPAddress.Parse("100.64.0.1")),
            ("Tailscale", "Tailscale Tunnel", false, IPAddress.Parse("100.64.0.2")),
            ("Tailscale", "Tailscale Tunnel", true, IPAddress.Parse("192.168.0.1")),
            ("Tailscale", "Tailscale Tunnel", true, IPAddress.Parse("100.64.0.3")),
        ]));
    }

    [Fact]
    public void OnlyCurrentWritableConnectionCanControl()
    {
        var controller = new ControlLease();
        var other = Guid.NewGuid();
        Assert.False(controller.Allows(SessionId, false));
        Assert.False(controller.TryTake(SessionId, true));
        Assert.True(controller.TryTake(SessionId, false));
        Assert.True(controller.Allows(SessionId, false));
        Assert.False(controller.Allows(SessionId, true));
        Assert.False(controller.Allows(other, false));
        Assert.True(controller.TryTake(other, false));
        Assert.False(controller.Release(SessionId));
        Assert.False(controller.Allows(SessionId, false));
        Assert.True(controller.Release(other));
        Assert.False(controller.Allows(other, false));
    }

    [Fact]
    public void OutputFrameMatchesWireByteOrder()
    {
        byte[] frame = OutputFrame.Encode(SessionId, 0x0000000102030405UL, "ABC"u8);
        Assert.Equal(Convert.FromHexString("0100112233445566778899AABBCCDDEEFF0000000102030405414243"), frame);
        Assert.True(OutputFrame.TryDecode(frame, out Guid sid, out ulong offset, out var data));
        Assert.Equal(SessionId, sid);
        Assert.Equal(0x0000000102030405UL, offset);
        Assert.Equal("ABC"u8.ToArray(), data.ToArray());
        Assert.False(OutputFrame.TryDecode(frame.AsSpan(0, 24), out _, out _, out _));
        frame[0] = 2;
        Assert.False(OutputFrame.TryDecode(frame, out _, out _, out _));
    }

    [Theory]
    [InlineData("SessionStart", null, "running")]
    [InlineData("UserPromptSubmit", null, "working")]
    [InlineData("PreToolUse", null, "working")]
    [InlineData("Notification", "permission_prompt", "approval")]
    [InlineData("Notification", "idle_prompt", "waiting")]
    [InlineData("Notification", "auth_success", null)]
    [InlineData("Stop", null, "waiting")]
    [InlineData("SessionEnd", null, null)]
    public void HooksOnlyMapKnownStatusEvents(string @event, string? notificationType, string? expected)
    {
        Assert.Equal(expected, HookStatus.Map(@event, notificationType));
    }

    [Theory]
    [InlineData(0, false, "completed")]
    [InlineData(1, false, "error")]
    [InlineData(0, true, "stopped")]
    [InlineData(-1073741510, false, "stopped")]
    public void ProcessExitOverridesHooks(int exitCode, bool closeRequested, string expected)
    {
        Assert.Equal(expected, HookStatus.Exit(exitCode, closeRequested));
    }

    [Fact]
    public void TranscriptUsesAssistantModelAndCountsEachMessageOnce()
    {
        var stats = new TranscriptStats();
        stats.AddLine("""{"type":"user","message":{"model":"ignored","usage":{"input_tokens":100}}}"""u8);
        stats.AddLine("""{"type":"assistant","message":{"id":"m1","model":"one","usage":{"input_tokens":10,"output_tokens":1,"cache_read_input_tokens":3}}}"""u8);
        stats.AddLine("""{"type":"assistant","message":{"id":"m1","model":"one","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":3}}}"""u8);
        stats.AddLine("""{"type":"assistant","message":{"id":"m2","model":"two","usage":{"input_tokens":21,"output_tokens":7,"cache_creation_input_tokens":6}}}"""u8);
        stats.AddLine("{"u8);
        Assert.Equal("two", stats.Model);
        Assert.Equal(new TokenUsage(31, 12, 3, 6), stats.Usage);
    }

    [Fact]
    public void TranscriptKeepsLastReportedMetadataAcrossEmptyAssistantUpdates()
    {
        var stats = new TranscriptStats();
        stats.AddLine("""{"type":"assistant","message":{"id":"m1","model":"one","usage":{"input_tokens":10}}}"""u8);
        stats.AddLine("""{"type":"assistant","message":{"id":"m1","usage":{}}}"""u8);
        Assert.Equal("one", stats.Model);
        Assert.Equal(new TokenUsage(10, 0, 0, 0), stats.Usage);
    }

    [Fact]
    public void TranscriptFinalReadRequiresPhysicalEofAndDoesNotRepeatTheRow()
    {
        using var stream = new MemoryStream("{} "u8.ToArray());
        var lines = new JsonLines(3);
        var rows = new List<byte[]>();
        bool Visit(ReadOnlyMemory<byte> row)
        {
            rows.Add(row.ToArray());
            return true;
        }

        lines.Read(stream, 2, Visit, includeFinalLine: true);
        Assert.Empty(rows);
        lines.Read(stream, 2, Visit, includeFinalLine: true);
        lines.Read(stream, 2, Visit, includeFinalLine: true);
        Assert.Equal("{} "u8.ToArray(), Assert.Single(rows));
    }

    [Fact]
    public void TranscriptWithNoAssistantMetadataLeavesStatsAbsent()
    {
        var stats = new TranscriptStats();
        stats.AddLine("""{"type":"assistant","message":{"content":[]}}"""u8);
        Assert.Null(stats.Model);
        Assert.Null(stats.Usage);
    }

    [Fact]
    public void LegacyHooksUseQuotedShellFormAndWaitForSessionEnd()
    {
        using var settings = JsonDocument.Parse(ClaudeCommand.HookSettings(@"C:\Program Files\DERMINAL\derminal-hook.exe"));
        var hooks = settings.RootElement.Field("hooks");
        string[] events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "SessionEnd"];
        Assert.Equal(events.Length, hooks.EnumerateObject().Count());
        foreach (string name in events)
        {
            var hook = Assert.Single(Assert.Single(hooks.Field(name).EnumerateArray()).Field("hooks").EnumerateArray());
            Assert.Equal("command", hook.Text("type"));
            Assert.Equal("'C:/Program Files/DERMINAL/derminal-hook.exe'", hook.Text("command"));
            Assert.Equal(JsonValueKind.Undefined, hook.Field("args").ValueKind);
            Assert.Equal(name != "SessionEnd", hook.Field("async").GetBoolean());
        }
    }

    [Fact]
    public void DiscoveryFindsFirstPromptInsteadOfToolResults()
    {
        using var tool = JsonDocument.Parse("""{"type":"user","cwd":"C:/app","message":{"content":[{"type":"tool_result","content":"no"}]}}""");
        using var prompt = JsonDocument.Parse("""{"type":"user","cwd":"C:/app","message":{"content":[{"type":"text","text":"first prompt"}]}}""");
        Assert.Null(ClaudeDiscovery.Prompt(tool.RootElement));
        Assert.Equal("first prompt", ClaudeDiscovery.Prompt(prompt.RootElement));
    }

    [Fact]
    public void DiscoveryOmitsLiveAndNilIdsFromResumableConversations()
    {
        var home = Directory.CreateTempSubdirectory("derminal-discovery-");
        try
        {
            var project = home.CreateSubdirectory("projects/fixture");
            var registry = home.CreateSubdirectory("sessions");
            int pid = Environment.ProcessId;
            File.WriteAllText(Path.Combine(registry.FullName, $"{pid}.json"),
                JsonSerializer.Serialize(new { pid, sessionId = SessionId, cwd = home.FullName }));
            Guid saved = Guid.NewGuid();
            Guid managed = Guid.NewGuid();
            foreach (Guid id in new[] { SessionId, saved, managed, Guid.Empty })
            {
                File.WriteAllText(Path.Combine(project.FullName, $"{id:D}.jsonl"),
                    """{"type":"user","cwd":"C:/fixture","message":{"content":"hello"}}""" + "\n");
            }

            var discovery = new ClaudeDiscovery(home.FullName);
            var (live, resumable) = discovery.Discover([managed]);
            Assert.Equal(SessionId, Assert.Single(live).SessionId);
            Assert.Equal(saved, Assert.Single(resumable).ClaudeSessionId);

            var filtered = discovery.Discover([managed], process => process.Id == pid);
            Assert.Empty(filtered.Live);
            Assert.Equal(saved, Assert.Single(filtered.Resumable).ClaudeSessionId);
        }
        finally
        {
            home.Delete(recursive: true);
        }
    }

    [Theory]
    [InlineData("\n")]
    [InlineData("")]
    public void DiscoveryUsesTheFirstNonblankConversationDirectory(string terminator)
    {
        var home = Directory.CreateTempSubdirectory("derminal-discovery-");
        try
        {
            var project = home.CreateSubdirectory("projects/fixture");
            File.WriteAllText(Path.Combine(project.FullName, $"{SessionId:D}.jsonl"), """
                {"type":"system","cwd":""}
                {"type":"system","cwd":"  "}
                {"type":"user","cwd":"C:/fixture","message":{"content":"hello"}}
                """ + terminator);

            var discovery = new ClaudeDiscovery(home.FullName);
            var item = Assert.Single(discovery.Discover([]).Resumable);
            Assert.Equal("C:/fixture", item.Cwd);
            Assert.Equal(item, discovery.Find(SessionId));
        }
        finally
        {
            home.Delete(recursive: true);
        }
    }
}
