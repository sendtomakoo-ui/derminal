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

public sealed partial class WssIntegrationTests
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
    public async Task InputChecksDecodedUtf8BytesAndRejectsBrokenTextWithoutDisconnecting()
    {
        await using var host = await TestHost.StartAsync();
        using var peer = await host.DesktopAsync();
        // A missing session distinguishes requests that passed validation without writing to a shell.
        Guid sid = Guid.NewGuid();
        foreach (string data in new[] { new string('\v', 65536), new string('é', 32768) })
        {
            await peer.SendAsync(new { t = "input", sid, id = Guid.NewGuid(), data });
            Assert.Equal("not_running", (await peer.ExpectAsync("nack")).Text("reason"));
            await peer.SendAsync(new { t = "input", sid, id = Guid.NewGuid(), data = data + "x" });
            Assert.Equal("input_too_large", (await peer.ExpectAsync("nack")).Text("reason"));
        }

        Guid id = Guid.NewGuid();
        await peer.SendTextAsync($$"""{"t":"input","sid":"{{sid}}","id":"{{id}}","data":"\ud800"}""");
        var rejected = await peer.ExpectAsync("nack");
        Assert.Equal(id, rejected.Field("id").GetGuid());
        Assert.Equal("invalid_request", rejected.Text("reason"));
        await peer.SendAsync(new { t = "ping", ts = 7 });
        Assert.Equal(7, (await peer.ExpectAsync("pong")).Field("ts").GetInt32());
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

    [Fact]
    public async Task PowerShellClaudeUsesHomeAndPublishesActivityAndAccountChangesOverWss()
    {
        await using var host = await TestHost.StartAsync(directory =>
        {
            File.Copy(Path.Combine(Environment.SystemDirectory, "cmd.exe"), Path.Combine(directory, "claude.exe"));
            string shim = Path.Combine(directory, "shell.cmd");
            File.WriteAllText(shim, "@\"%~dp0claude.exe\" /d /q /c \"set /p reply= <CONIN$\"\r\n");
            return ClaudeCommand.PowerShellArguments(shim);
        });
        using var desktop = await host.DesktopAsync();
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        await desktop.SendAsync(new { t = "settings_set", approvedDirs = new[] { home } });
        await desktop.ExpectAsync("settings");
        using var phone = await host.AuthenticateAsync(await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: false));
        await phone.SendAsync(new { t = "create", mode = "powershellClaude", id = "shell", title = "console", group = "test" });
        var item = (await phone.ExpectAsync("session_update")).Field("item");
        Assert.Equal("powershell", item.Text("kind"));
        Assert.Equal("unknown", item.Text("activity"));
        Assert.Equal(JsonValueKind.Null, item.Field("claudeSessionId").ValueKind);
        Assert.Equal(ApprovedDirectory.Resolve(home), item.Text("cwd"));
        Assert.Equal("console", item.Text("title"));
        Assert.Equal("test", item.Text("group"));
        Guid sid = item.Field("sid").GetGuid();
        Assert.Equal(sid, (await phone.ExpectAsync("created", msg => msg.Text("id") == "shell")).Field("sid").GetGuid());
        await phone.ExpectAsync("session_update", msg => msg.Field("item").Text("activity") == "claude");
        host.StartAccountMonitor("""{"loggedIn":false}""");
        AssertAccount(await phone.ExpectAsync("host_status"), "loggedOut", null);
        host.SetAccountResult("""{"loggedIn":true,"authMethod":"claude.ai","email":"ignored"}""");
        await phone.SendAsync(new { t = "input", sid, id = Guid.NewGuid(), data = "done\r" });
        var prompt = await phone.ExpectAsync("session_update", msg => msg.Field("item").Text("activity") == "powershell");
        Assert.Equal(sid, prompt.Field("item").Field("sid").GetGuid());
        AssertAccount(await phone.ExpectAsync("host_status").WaitAsync(TimeSpan.FromSeconds(8)), "loggedIn", "account");
        await phone.SendAsync(new { t = "close", sid, force = true });
        Assert.Equal(sid, (await phone.ExpectAsync("session_removed")).Field("sid").GetGuid());
    }

    [Fact]
    public async Task PowerShellCreateRejectsMixedLaunchParametersAndReadOnlyClients()
    {
        await using var host = await TestHost.StartAsync(CmdReader);
        using var desktop = await host.DesktopAsync();
        using var phone = await host.AuthenticateAsync(await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: true));
        const string mode = "powershellClaude";
        const string id = "conflict";
        foreach (object request in new object[]
        {
            new { t = "create", mode, id, cwd = host.DirectoryPath },
            new { t = "create", mode, id, resume = true },
            new { t = "create", mode, id, claudeSessionId = Guid.NewGuid() },
            new { t = "resume", mode, id, cwd = host.DirectoryPath },
            new { t = "resume", mode, id, claudeSessionId = Guid.NewGuid() },
        })
        {
            await phone.SendAsync(request);
            var error = await phone.ExpectAsync("error");
            Assert.Equal("invalid_request", error.Text("reason"));
            Assert.Equal(id, error.Text("id"));
        }

        await phone.SendAsync(new { t = "create", mode, id });
        Assert.Equal("read_only", (await phone.ExpectAsync("error")).Text("reason"));
    }

    [Fact]
    public async Task SnapshotsPageByEncodedBytesBeforeUpdatesAndTruncateForLegacyPeers()
    {
        var now = DateTimeOffset.UtcNow;
        var ids = Enumerable.Range(0, 200).Select(_ => Guid.NewGuid()).ToArray();
        await using var host = await TestHost.StartAsync(seed: store =>
        {
            string path = new('é', 4000); // Escaped JSON exceeds four MiB across these sessions.
            for (int i = 0; i < ids.Length; i++)
            {
                store.Save(new SessionItem(ids[i], null, "original", path, "", false, "powershell", "completed",
                    now, now.AddSeconds(-i), 0, null, null, null, 120, 30, 0));
            }
        });
        using var desktop = await host.DesktopAsync();
        var paired = await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: false);
        using var paged = await host.AuthenticateAsync(paired, ["snapshot_pages"]);
        using var legacy = await host.AuthenticateAsync(paired);
        foreach (var auth in new[] { desktop.Auth, paged.Auth, legacy.Auth })
        {
            var capabilities = auth.Field("capabilities");
            Assert.Equal(JsonValueKind.Array, capabilities.ValueKind);
            Assert.Subset(capabilities.EnumerateArray().Select(c => c.GetString()).ToHashSet(StringComparer.Ordinal),
                new HashSet<string?>(["powershell_claude", "session_activity", "claude_account", "snapshot_pages", "theme_sync"], StringComparer.Ordinal));
        }

        // Queue another snapshot and a change before draining either socket.
        await paged.SendAsync(new { t = "list" });
        await paged.SendAsync(new { t = "rename", sid = ids[0], value = "after" });
        await ReadPagesAsync();
        await paged.NextAsync("host_status");
        await ReadPagesAsync();
        Assert.Equal("after", (await paged.NextAsync("session_update")).Field("item").Text("title"));
        var single = await legacy.NextAsync("sessions");
        Assert.Equal(JsonValueKind.Undefined, single.Field("more").ValueKind);
        int count = single.Field("items").GetArrayLength();
        Assert.InRange(count, 1, ids.Length - 1);
        Assert.Equal(ids.Take(count), single.Field("items").EnumerateArray().Select(item => item.Field("sid").GetGuid()));
        await legacy.NextAsync("host_status");
        Assert.Equal("after", (await legacy.NextAsync("session_update")).Field("item").Text("title"));
        await legacy.SendAsync(new { t = "list" });
        await legacy.SendAsync(new { t = "ping", ts = 1 });
        Assert.Equal("after", (await legacy.NextAsync("sessions")).Field("items")[0].Text("title"));
        await legacy.NextAsync("pong");
        Assert.Contains("sessions_truncated", File.ReadAllText(Path.Combine(host.DirectoryPath, "host.log")), StringComparison.Ordinal);

        async Task ReadPagesAsync()
        {
            var seen = new List<Guid>();
            int pages = 0;
            do
            {
                var page = await paged.NextAsync("sessions");
                pages++;
                Assert.NotEmpty(page.Field("items").EnumerateArray());
                foreach (var item in page.Field("items").EnumerateArray())
                {
                    Assert.Equal("original", item.Text("title"));
                    Assert.Equal("unknown", item.Text("activity"));
                    seen.Add(item.Field("sid").GetGuid());
                }

                if (seen.Count >= ids.Length)
                {
                    Assert.NotEqual(JsonValueKind.True, page.Field("more").ValueKind);
                    break;
                }

                Assert.Equal(JsonValueKind.True, page.Field("more").ValueKind);
            }
            while (true);
            Assert.True(pages >= 3);
            Assert.Equal(ids, seen);
        }
    }

    [Fact]
    public async Task ThemeWireCarriesNestedObjectsWithoutDoubleEncodingOrEcho()
    {
        await using var host = await TestHost.StartAsync();
        using var sender = await host.DesktopAsync();
        using var receiver = await host.DesktopAsync();
        await sender.SendAsync(new { t = "theme_set", json = new { fontSize = 17, layout = new { radius = 6 } } });
        await sender.SendAsync(new { t = "ping", ts = 2 });
        await sender.NextAsync("pong");
        var theme = (await receiver.NextAsync("theme")).Field("json");
        Assert.Equal(JsonValueKind.Object, theme.ValueKind);
        Assert.Equal(6, theme.Field("layout").Field("radius").GetInt32());
        await sender.SendAsync(new { t = "theme_get" });
        Assert.Equal(17, (await sender.NextAsync("theme")).Field("json").Field("fontSize").GetInt32());
    }

    [Fact]
    public async Task ControlDenialsIdentifyOnlyTheFailedRequestAndSession()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var sid = Guid.NewGuid();
        var id = Guid.NewGuid();
        await desktop.SendAsync(new { t = "take_control", sid, id });
        var error = await desktop.ExpectAsync("error");
        Assert.Equal("control_denied", error.Text("code"));
        Assert.Equal(sid, error.Field("sid").GetGuid());
        Assert.Equal(id, error.Field("id").GetGuid());
        Assert.Equal("not_running", error.Text("reason"));
        Assert.Contains("control_denied", desktop.Auth.Field("capabilities").EnumerateArray().Select(c => c.GetString()));
    }

    [Fact]
    public async Task SharedThemeRequiresWriteAccessAndBroadcastsOnlyCommittedObjectsToOtherClients()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var offer = await host.OfferAsync(desktop);
        using var stranger = await host.OpenPhoneAsync(offer);
        await stranger.ExpectAsync("hello");
        await stranger.SendAsync(new { t = "theme_set", json = new { color = "red" } });
        await stranger.ExpectAsync("auth_fail");
        var paired = await host.PairAsync(desktop, offer, readOnly: true);
        using var reader = await host.AuthenticateAsync(paired);
        await reader.SendAsync(new { t = "theme_get" });
        Assert.Equal(JsonValueKind.Null, (await reader.ExpectAsync("theme")).Field("json").ValueKind);
        await reader.SendAsync(new { t = "theme_set", json = new { color = "red" } });
        Assert.Equal("read_only", (await reader.NextAsync("error")).Text("reason"));
        await desktop.SendAsync(new { t = "theme_set", json = new { color = "blue" } });
        Assert.Equal("blue", (await reader.NextAsync("theme")).Field("json").Text("color"));
        await desktop.SendAsync(new { t = "set_readonly", deviceId = paired.DeviceId, value = false });
        await reader.NextAsync("auth_ok");
        await desktop.ExpectAsync("devices", msg => !msg.Field("items")[0].Field("readOnly").GetBoolean());
        await reader.SendAsync(new { t = "theme_set", json = new { color = "green" } });
        await reader.SendAsync(new { t = "ping", ts = 1 });
        await reader.NextAsync("pong");
        Assert.Equal("green", (await desktop.NextAsync("theme")).Field("json").Text("color"));
        using var fresh = await host.AuthenticateAsync(paired with { ReadOnly = false });
        await fresh.SendAsync(new { t = "theme_get" });
        Assert.Equal("green", (await fresh.ExpectAsync("theme")).Field("json").Text("color"));
        using var reopened = new HostStore(Path.Combine(host.DirectoryPath, "derminal.db"));
        Assert.Equal("green", reopened.Theme().Text("color"));
    }

    [Fact]
    public async Task ThemeLimitCountsUtf8ObjectBytesAndInvalidWritesPreservePreviousTheme()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        using var phone = await host.AuthenticateAsync(await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: false));
        string value = new('é', (65536 - 8) / 2);
        string request = "{\"t\":\"theme_set\",\"json\":{\"x\":\"" + value;
        await phone.SendTextAsync(request + "\"}}");
        await phone.SendAsync(new { t = "ping", ts = 1 });
        await phone.ExpectAsync("pong");
        Assert.Equal(value, (await desktop.ExpectAsync("theme")).Field("json").Text("x"));
        await phone.SendTextAsync(request + "a\"}}");
        Assert.Equal("theme_too_large", (await phone.NextAsync("error")).Text("reason"));
        foreach (string invalid in new[] { "null", "[]", "42", "\"{}\"", "{\"x\":\"\\ud800\"}" })
        {
            await phone.SendTextAsync("{\"t\":\"theme_set\",\"json\":" + invalid + "}");
            Assert.Equal("invalid_request", (await phone.NextAsync("error")).Text("reason"));
        }

        await phone.SendAsync(new { t = "theme_get" });
        Assert.Equal(value, (await phone.NextAsync("theme")).Field("json").Text("x"));
    }

    [Fact]
    public async Task AccountStatusCachesResultsProbesOnceAndDoesNotRepeatUnchangedValues()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var paired = await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: true);
        using var phone = await host.AuthenticateAsync(paired);
        await phone.SendAsync(new { t = "ping", ts = 1 });
        await phone.NextAsync("sessions");
        AssertAccount(await phone.NextAsync("host_status"), "unknown", null);
        await phone.NextAsync("pong");
        host.StartAccountMonitor("""{"loggedIn":true,"authMethod":"api_key","extra":"ignored"}""");
        await host.AccountCheckedAsync();
        AssertAccount(await phone.NextAsync("host_status"), "loggedIn", "apiKey");
        host.Clock.Advance(TimeSpan.FromSeconds(9));
        using var another = await host.AuthenticateAsync(paired);
        AssertAccount(await another.ExpectAsync("host_status"), "loggedIn", "apiKey");
        host.Clock.Advance(TimeSpan.FromSeconds(1));
        await host.AccountCheckedAsync();
        await phone.SendAsync(new { t = "ping", ts = 2 });
        await phone.NextAsync("pong");
        host.SetAccountResult("not JSON");
        host.Clock.Advance(TimeSpan.FromSeconds(10));
        await host.AccountCheckedAsync();
        AssertAccount(await phone.NextAsync("host_status"), "unknown", null);
        Assert.Equal<string>(["help", "status", "status", "status"], File.ReadAllLines(Path.Combine(host.DirectoryPath, "calls.txt")));
    }

    [Theory]
    [InlineData(false, "unknown", null)]
    [InlineData(true, "loggedIn", "apiKey")]
    public async Task UnsupportedAuthStatusFallsBackToKeyPresenceOnly(bool keyPresent, string state, string? method)
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var paired = await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: true);
        Assert.Equal(JsonValueKind.Array, desktop.Auth.Field("capabilities").ValueKind);
        host.StartAccountMonitor("unsupported", keyPresent);
        await host.AccountCheckedAsync();
        using var phone = await host.AuthenticateAsync(paired);
        AssertAccount(await phone.ExpectAsync("host_status"), state, method);
        Assert.Equal("help", Assert.Single(File.ReadAllLines(Path.Combine(host.DirectoryPath, "calls.txt"))));
        string log = File.ReadAllText(Path.Combine(host.DirectoryPath, "host.log"));
        Assert.Contains(Path.Combine(host.DirectoryPath, "fake claude.cmd"), log, StringComparison.Ordinal);
        Assert.DoesNotContain("auth status", log, StringComparison.Ordinal);
    }

    [Fact]
    public async Task HangingAuthCommandIsKilledWhileWssStaysResponsive()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        using var phone = await host.AuthenticateAsync(await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: true));
        await phone.SendAsync(new { t = "ping", ts = 1 });
        await phone.NextAsync("sessions");
        AssertAccount(await phone.NextAsync("host_status"), "unknown", null);
        await phone.NextAsync("pong");
        host.StartAccountMonitor("hang");
        string path = Path.Combine(host.DirectoryPath, "child.pid");
        while (!File.Exists(path))
        {
            await Task.Delay(25, host.Cancellation);
        }

        int pid = int.Parse(File.ReadAllText(path), CultureInfo.InvariantCulture);
        using var child = System.Diagnostics.Process.GetProcessById(pid);
        await phone.SendAsync(new { t = "ping", ts = 2 });
        await phone.NextAsync("pong").WaitAsync(TimeSpan.FromSeconds(2));
        Assert.False(child.HasExited);
        await host.AccountCheckedAsync();
        await child.WaitForExitAsync(host.Cancellation).WaitAsync(TimeSpan.FromSeconds(2));
        Assert.Contains("claude_auth_timeout", File.ReadAllText(Path.Combine(host.DirectoryPath, "host.log")), StringComparison.Ordinal);
        await phone.SendAsync(new { t = "ping", ts = 3 });
        await phone.NextAsync("pong");
    }

    private static void AssertAccount(JsonElement message, string state, string? method)
    {
        var account = message.Field("claudeAccount");
        Assert.Equal(state, account.Text("state"));
        Assert.Equal(method, account.Text("method"));
        Assert.Equal(method is null ? JsonValueKind.Null : JsonValueKind.String, account.Field("method").ValueKind);
        Assert.Equal<string>(["method", "state"], account.EnumerateObject().Select(p => p.Name).Order(StringComparer.Ordinal));
        Assert.DoesNotContain("ignored", message.GetRawText(), StringComparison.Ordinal);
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
        private Task _monitor = Task.CompletedTask;
        private readonly SemaphoreSlim _checked = new(0);

        private TestHost(Func<string, (string Executable, string CommandLine)>? terminalCommand, Action<HostStore>? seed)
        {
            _store = new(Path.Combine(DirectoryPath, "derminal.db"));
            seed?.Invoke(_store);
            var log = new HostLog(DirectoryPath);
            _sessions = new(_store, log, terminalCommand?.Invoke(DirectoryPath), new ClaudeDiscovery(DirectoryPath));
            string certPath = Path.Combine(DirectoryPath, "cert.pfx.dpapi");
            using var generated = HostFiles.LoadCertificate(certPath);
            _certificate = HostFiles.LoadCertificate(certPath);
            Assert.Equal(generated.GetCertHash(HashAlgorithmName.SHA256), _certificate.GetCertHash(HashAlgorithmName.SHA256));
            _protocol = new(_store, _sessions, log, _token, _certificate.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant(),
                shutdown: () => _shutdown.TrySetResult(), clock: Clock);
            _server = new(_protocol, _sessions, log, _token, testRemoteEndpoint: new(IPAddress.Loopback, 0));
            _local = _server.Local();
        }

        public SessionManager Sessions => _sessions;
        public TestClock Clock { get; } = new();
        public string DirectoryPath => _directory.FullName;
        public CancellationToken Cancellation => _lifetime.Token;
        public Task ShutdownRequested => _shutdown.Task;

        public static async Task<TestHost> StartAsync(Func<string, (string Executable, string CommandLine)>? terminalCommand = null,
            Action<HostStore>? seed = null)
        {
            var host = new TestHost(terminalCommand, seed);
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

        public Uri LocalUri => new UriBuilder(_local.Urls.Single()) { Scheme = "ws", Path = "/v1" }.Uri;

        public async Task<TestPeer> DesktopAsync()
        {
            var desktop = TestPeer.Create(Cancellation);
            await desktop.ConnectAsync(LocalUri);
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

        public void SetAccountResult(string text) => File.WriteAllText(Path.Combine(DirectoryPath, "status.json"), text);

        public Task AccountCheckedAsync() => _checked.WaitAsync(Cancellation).WaitAsync(TimeSpan.FromSeconds(10));

        public void StartAccountMonitor(string result, bool keyPresent = false)
        {
            SetAccountResult(result);
            string cli = Path.Combine(DirectoryPath, "fake claude.cmd");
            File.WriteAllText(cli, """
                @echo off
                if not "%~1 %~2"=="auth status" exit /b 2
                if "%~3"=="--help" goto help
                if not "%~3"=="--json" exit /b 3
                echo status>>"%~dp0calls.txt"
                set /p result=<"%~dp0status.json"
                if "%result%"=="hang" goto hang
                type "%~dp0status.json"
                exit /b 0
                :help
                echo help>>"%~dp0calls.txt"
                set /p result=<"%~dp0status.json"
                if "%result%"=="unsupported" exit /b 1
                echo Usage: claude auth status [options] --json
                exit /b 0
                :hang
                pushd "%~dp0"
                "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "$PID | Set-Content -Encoding Ascii child.tmp; Move-Item child.tmp child.pid; Start-Sleep 30"
                """.ReplaceLineEndings(), Encoding.ASCII);
            var auth = new ClaudeAuth(new HostLog(DirectoryPath), Clock, cli, () => keyPresent);
            _monitor = auth.RunAsync(_sessions, _protocol.HasAuthenticatedClients, account =>
            {
                _protocol.UpdateAccount(account);
                _checked.Release();
            }, Cancellation);
        }

        public async Task<TestPeer> AuthenticateAsync(Paired paired, string[]? clientCapabilities = null)
        {
            var peer = await OpenPhoneAsync(paired.Offer);
            var challenge = await peer.NextAsync("hello");
            if (clientCapabilities is not null)
            {
                Assert.Equal(JsonValueKind.Array, challenge.Field("capabilities").ValueKind);
                Assert.Contains("snapshot_pages", challenge.Field("capabilities").EnumerateArray().Select(c => c.GetString()));
            }

            string mac = Mac(paired.Secret, paired.DeviceId, challenge.Text("nonce")!);
            await peer.SendAsync(new { t = "auth", paired.DeviceId, mac, clientCapabilities });
            peer.Auth = await peer.NextAsync("auth_ok");
            Assert.Equal(paired.DeviceId, peer.Auth.Text("deviceId"));
            Assert.Equal(paired.ReadOnly, peer.Auth.Field("readOnly").GetBoolean());
            return peer;
        }

        public async ValueTask DisposeAsync()
        {
            _protocol.CloseAll();
            await _lifetime.CancelAsync();
            await Task.WhenAll(_remote, _monitor, HostServer.StopAsync(_local), _sessions.StopAsync());
            _checked.Dispose();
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

        public ValueTask SendTextAsync(string text) => _socket.SendAsync(Encoding.UTF8.GetBytes(text).AsMemory(),
            WebSocketMessageType.Text, endOfMessage: true, cancellation);

        public async Task<JsonElement> NextAsync(string type)
        {
            var frame = await ReceiveAsync();
            Assert.Equal(WebSocketMessageType.Text, frame.Type);
            Assert.InRange(frame.Bytes.Length, 1, 2 * 1024 * 1024 - 1);
            using var doc = JsonDocument.Parse(frame.Bytes);
            Assert.Equal(type, doc.RootElement.Text("t"));
            return doc.RootElement.Clone();
        }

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

