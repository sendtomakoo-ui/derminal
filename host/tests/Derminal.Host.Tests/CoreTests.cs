using System.Collections;
using System.Net;
using System.Reflection;
using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class CoreTests
{
    private static readonly Guid SessionId = Guid.Parse("00112233-4455-6677-8899-aabbccddeeff");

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
    public void TranscriptWithNoAssistantMetadataLeavesStatsAbsent()
    {
        var stats = new TranscriptStats();
        stats.AddLine("""{"type":"assistant","message":{"content":[]}}"""u8);
        Assert.Null(stats.Model);
        Assert.Null(stats.Usage);
    }

    [Fact]
    public void AllStatusHooksAreNonBlockingCommandHooks()
    {
        using var settings = JsonDocument.Parse(ClaudeCommand.HookSettings(@"C:\Program Files\DERMINAL\derminal-hook.exe"));
        var hooks = settings.RootElement.Field("hooks");
        string[] events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "Notification", "Stop", "SessionEnd"];
        Assert.Equal(events.Length, hooks.EnumerateObject().Count());
        foreach (string name in events)
        {
            var hook = Assert.Single(Assert.Single(hooks.Field(name).EnumerateArray()).Field("hooks").EnumerateArray());
            Assert.Equal("command", hook.Text("type"));
            Assert.Equal(JsonValueKind.True, hook.Field("async").ValueKind);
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
    public void DiscoveryUsesTheFirstNonblankConversationDirectory()
    {
        var home = Directory.CreateTempSubdirectory("derminal-discovery-");
        try
        {
            var project = home.CreateSubdirectory("projects/fixture");
            File.WriteAllText(Path.Combine(project.FullName, $"{SessionId:D}.jsonl"), """
                {"type":"system","cwd":""}
                {"type":"system","cwd":"  "}
                {"type":"user","cwd":"C:/fixture","message":{"content":"hello"}}
                """ + "\n");

            var discovery = new ClaudeDiscovery(home.FullName);
            var item = Assert.Single(discovery.Resumable());
            Assert.Equal("C:/fixture", item.Cwd);
            Assert.Equal(item, discovery.Find(SessionId));
        }
        finally
        {
            home.Delete(recursive: true);
        }
    }
}
