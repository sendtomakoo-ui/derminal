using System.Reflection;
using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed partial class WssIntegrationTests
{
    [Fact]
    public async Task PowerShellResumeRequiresApprovedMatchingDirectoryAndAnInactiveConversation()
    {
        await using var host = await TestHost.StartAsync(CmdReader);
        using var desktop = await host.DesktopAsync();
        var cwd = host.DirectoryPath;
        var other = Directory.CreateDirectory(Path.Combine(cwd, "other")).FullName;
        var claudeSessionId = Guid.NewGuid();
        var project = Directory.CreateDirectory(Path.Combine(cwd, "projects", "test"));
        File.WriteAllText(Path.Combine(project.FullName, $"{claudeSessionId:D}.jsonl"),
            JsonSerializer.Serialize(new { type = "user", cwd, message = new { content = "prompt" } }));
        using var phone = await host.AuthenticateAsync(await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: false));
        const string mode = "powershellClaude";
        var resume = new { t = "resume", id = "resume", mode, cwd, claudeSessionId };
        await phone.SendAsync(resume);
        Assert.Equal("cwd_not_approved", (await phone.ExpectAsync("error")).Text("reason"));
        await desktop.SendAsync(new { t = "settings_set", approvedDirs = new[] { cwd } });
        await desktop.ExpectAsync("settings");
        await phone.SendAsync(new { t = "resume", id = "mismatch", mode, cwd = other, claudeSessionId });
        Assert.Equal("resume_cwd_mismatch", (await phone.ExpectAsync("error")).Text("reason"));
        await phone.SendAsync(resume);
        var item = (await phone.ExpectAsync("session_update")).Field("item");
        Assert.Equal("powershell", item.Text("kind"));
        Assert.Equal(ApprovedDirectory.Resolve(cwd), item.Text("cwd"));
        Assert.Equal("fixture", item.Text("controllerName"));
        var sid = (await phone.ExpectAsync("created")).Field("sid").GetGuid();
        Assert.Empty(host.Sessions.Discover().Resumable);
        await phone.SendAsync(resume);
        Assert.Equal("session_live", (await phone.ExpectAsync("error")).Text("reason"));
        var payload = JsonSerializer.SerializeToElement(new { session_id = claudeSessionId, cwd });
        host.Sessions.Hook(sid, "SessionStart", payload);
        host.Sessions.Hook(sid, "SessionEnd", payload);
        Assert.Equal(claudeSessionId, Assert.Single(host.Sessions.Discover().Resumable).ClaudeSessionId);
        await phone.SendAsync(resume);
        var newSid = (await phone.ExpectAsync("created")).Field("sid").GetGuid();
        Assert.NotEqual(sid, newSid);
        Assert.Equal(2, host.Sessions.List().Length);
        Assert.Contains("powershell_resume", phone.Auth.Field("capabilities").EnumerateArray().Select(c => c.GetString()));
    }

    [Fact]
    public async Task AuditPagesAreExclusiveAndEchoInt64Cursor()
    {
        await using var host = await TestHost.StartAsync(seed: store =>
        {
            store.Audit("connect", "local", null, null);
            store.Audit("disconnect", "local", null, null);
        });
        using var desktop = await host.DesktopAsync();
        await desktop.SendAsync(new { t = "audit", limit = 2 });
        var page = await desktop.ExpectAsync("audit");
        Assert.Equal(JsonValueKind.True, page.Field("more").ValueKind);
        Assert.Equal(JsonValueKind.Undefined, page.Field("before").ValueKind);
        Assert.Equal(2, page.Field("items").GetArrayLength());
        long before = page.Field("items")[1].Field("id").GetInt64();
        await desktop.SendAsync(new { t = "audit", before, limit = 1 });
        page = await desktop.NextAsync("audit");
        Assert.Equal(before, page.Field("before").GetInt64());
        Assert.Equal(JsonValueKind.Undefined, page.Field("more").ValueKind);
        Assert.True(Assert.Single(page.Field("items").EnumerateArray()).Field("id").GetInt64() < before);
        await desktop.SendAsync(new { t = "audit", before = long.MinValue });
        page = await desktop.NextAsync("audit");
        Assert.Equal(long.MinValue, page.Field("before").GetInt64());
        Assert.Empty(page.Field("items").EnumerateArray());
        Assert.Contains("audit_paging", desktop.Auth.Field("capabilities").EnumerateArray().Select(c => c.GetString()));
    }

    [Fact]
    public async Task PairedControllerNameFollowsLeaseInSnapshotAndUpdates()
    {
        await using var host = await TestHost.StartAsync(CmdReader);
        using var desktop = await host.DesktopAsync();
        using var phone = await host.AuthenticateAsync(await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: false));
        await desktop.SendAsync(new { t = "create", cwd = host.DirectoryPath, id = "create" });
        var item = (await desktop.ExpectAsync("session_update")).Field("item");
        Assert.Null(item.Text("controllerName"));
        var sid = item.Field("sid").GetGuid();
        await phone.SendAsync(new { t = "take_control", sid });
        item = (await desktop.ExpectAsync("session_update", msg => msg.Field("item").Text("controller") != "local")).Field("item");
        Assert.Equal("fixture", item.Text("controllerName"));
        await desktop.SendAsync(new { t = "list" });
        Assert.Equal("fixture", (await desktop.ExpectAsync("sessions")).Field("items")[0].Text("controllerName"));
        await desktop.SendAsync(new { t = "take_control", sid });
        Assert.Null((await desktop.ExpectAsync("session_update")).Field("item").Text("controllerName"));
    }

    [Fact]
    public async Task SlowCloseDoesNotBlockOtherMessagesOrLoseErrors()
    {
        await using var host = await TestHost.StartAsync(CmdReader);
        using var desktop = await host.DesktopAsync();
        await desktop.SendAsync(new { t = "close", sid = Guid.NewGuid(), force = true });
        Assert.Equal("unknown_session", (await desktop.ExpectAsync("error")).Text("reason"));
        await desktop.SendAsync(new { t = "create", cwd = host.DirectoryPath, id = "create" });
        var sid = (await desktop.ExpectAsync("created")).Field("sid").GetGuid();
        // Hold the final await in CloseAsync until we see a pong on the same socket.
        var field = typeof(SessionManager).GetField("_terminals", BindingFlags.Instance | BindingFlags.NonPublic)!;
        var terminal = ((System.Collections.IDictionary)field.GetValue(host.Sessions)!)[sid]!;
        var watch = terminal.GetType().GetProperty("Watch")!;
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        watch.SetValue(terminal, Task.WhenAll((Task)watch.GetValue(terminal)!, release.Task));
        try
        {
            await desktop.SendAsync(new { t = "close", sid, force = true });
            await desktop.SendAsync(new { t = "ping", ts = 123 });
            await desktop.ExpectAsync("pong").WaitAsync(TimeSpan.FromSeconds(3));
        }
        finally
        {
            release.SetResult();
        }

        Assert.Equal(sid, (await desktop.ExpectAsync("session_removed")).Field("sid").GetGuid());
    }

    [Fact]
    public async Task AccountProbeRetriesAfterInitialFailure()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        host.StartAccountMonitor("unsupported");
        await host.AccountCheckedAsync();
        host.SetAccountResult("""{"loggedIn":false}""");
        host.Clock.Advance(TimeSpan.FromSeconds(10));
        await host.AccountCheckedAsync();
        Assert.Equal<string>(["help", "help", "status"], File.ReadAllLines(Path.Combine(host.DirectoryPath, "calls.txt")));
        AssertAccount(await desktop.ExpectAsync("host_status"), "loggedOut", null);
    }

    [Fact]
    public async Task AccountProbeWaitsForAuthenticatedClient()
    {
        await using var host = await TestHost.StartAsync();
        host.StartAccountMonitor("""{"loggedIn":false}""");
        await Task.Delay(1500, host.Cancellation);
        Assert.False(File.Exists(Path.Combine(host.DirectoryPath, "calls.txt")));
        using var desktop = await host.DesktopAsync();
        await host.AccountCheckedAsync().WaitAsync(TimeSpan.FromSeconds(4));
        Assert.Equal<string>(["help", "status"], File.ReadAllLines(Path.Combine(host.DirectoryPath, "calls.txt")));
    }
}
