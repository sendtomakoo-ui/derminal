using System.Diagnostics;
using System.Security.AccessControl;
using System.Text;
using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class ConversationNameTests : IDisposable
{
    private const string Prompt = """{"type":"user","cwd":"C:/fixture","message":{"content":"hello"}}""";
    private readonly DirectoryInfo _home = Directory.CreateTempSubdirectory("derminal-names-");
    private readonly Guid _id = Guid.NewGuid();
    private readonly ClaudeDiscovery _discovery;
    private readonly string _file;

    public ConversationNameTests()
    {
        _file = Path.Combine(_home.CreateSubdirectory("projects/fixture").FullName, $"{_id:D}.jsonl");
        _discovery = new(_home.FullName);
    }

    public void Dispose() => _home.Delete(recursive: true);

    [Fact]
    public void NewestChosenNameWinsOverSuggestedNames()
    {
        Write(Prompt, """{"type":"ai-title","aiTitle":"Suggested"}""");
        Assert.Equal("Suggested", _discovery.Find(_id)?.Title);
        Write(Prompt, """{"type":"custom-title","customTitle":"First"}""", """{"type":"custom-title","customTitle":"Second"}""",
            """{"type":"ai-title","aiTitle":"Suggested"}""", """{"type":"custom-title","customT""");
        Assert.Equal("Second", _discovery.Find(_id)?.Title);
        Write(Prompt, """{"type":"user","message":{"content":"say \"custom-title\""}}""");
        Assert.Null(_discovery.Find(_id)?.Title);
    }

    [Fact]
    public void NameIsFoundAtTheEndOfALongConversation()
    {
        string filler = JsonSerializer.Serialize(new { type = "assistant", text = new string('x', 100_000) });
        Write(Prompt, filler, filler, filler, """{"type":"custom-title","customTitle":"Last"}""");
        Assert.Equal("Last", _discovery.Find(_id)?.Title);
    }

    [Theory]
    [InlineData("\n")]
    [InlineData("")]
    public void RenameAddsOneRowAndKeepsEverythingElse(string end)
    {
        File.WriteAllText(_file, Prompt + end);
        const string title = "Bob's \"café\" \\ 🚀";
        Assert.True(_discovery.Rename(_id, title));
        string[] rows = File.ReadAllText(_file).Split('\n');
        Assert.Equal(3, rows.Length);
        Assert.Equal(Prompt, rows[0]);
        Assert.Equal(string.Empty, rows[2]);
        using var row = JsonDocument.Parse(rows[1]);
        Assert.Equal(["type", "customTitle", "sessionId"], row.RootElement.EnumerateObject().Select(static field => field.Name));
        Assert.Equal("custom-title", row.RootElement.Text("type"));
        Assert.Equal(title, row.RootElement.Text("customTitle"));
        Assert.Equal(_id.ToString("D"), row.RootElement.Text("sessionId"));
        Assert.Equal(title, _discovery.Find(_id)?.Title);
    }

    [Fact]
    public async Task RenameWaitsForARowClaudeIsStillWriting()
    {
        const string row = """{"type":"assistant","text":"one row in many writes"}""";
        Write(Prompt);
        using var claude = new FileInfo(_file).Create(FileMode.Open, FileSystemRights.AppendData, FileShare.ReadWrite | FileShare.Delete, 1,
            FileOptions.None, null);
        claude.Write(Encoding.UTF8.GetBytes(row[..1]));
        var rename = Task.Run(() => _discovery.Rename(_id, "Named"));
        foreach (char next in row[1..15])
        {
            await Task.Delay(10);
            claude.Write([(byte)next]);
        }

        claude.Write(Encoding.UTF8.GetBytes(row[15..] + "\n"));
        Assert.True(await rename);
        using (var reader = new StreamReader(JsonLines.Open(_file)))
        {
            Assert.Equal([Prompt, row], (await reader.ReadToEndAsync()).Split('\n').Take(2));
        }

        Assert.Equal("Named", _discovery.Find(_id)?.Title);
    }

    [Fact]
    public async Task RenameNeverOverwritesRowsClaudeIsWriting()
    {
        const int count = 100;
        Write(Prompt);
        bool renaming = true;
        // Like Claude: append-only, and open to other writers. A writer that locks the file could never overlap a rename.
        using var claude = new FileInfo(_file).Create(FileMode.Open, FileSystemRights.AppendData, FileShare.ReadWrite | FileShare.Delete, 1,
            FileOptions.None, null);
        var writer = Task.Run(() =>
        {
            int written = 0;
            for (; written == 0 || Volatile.Read(ref renaming); written++)
            {
                claude.Write(Encoding.UTF8.GetBytes($$"""{"type":"assistant","n":{{written}}}""" + "\n"));
            }

            return written;
        });
        int renamed = 0;
        for (int i = 0; i < count; i++)
        {
            renamed += _discovery.Rename(_id, $"name {i}") ? 1 : 0;
        }

        Volatile.Write(ref renaming, false);
        int written = await writer;
        Assert.Equal(count, renamed);
        string[] rows;
        using (var reader = new StreamReader(JsonLines.Open(_file)))
        {
            rows = (await reader.ReadToEndAsync()).Split('\n', StringSplitOptions.RemoveEmptyEntries);
        }

        Assert.Equal(1 + count + written, rows.Length);
        Assert.All(rows, static row => JsonDocument.Parse(row).Dispose());
    }

    [Fact]
    public void RenameNeedsAnExistingWritableFileInsideTheProjectsFolder()
    {
        Assert.False(_discovery.Rename(_id, "missing"));
        Assert.False(File.Exists(_file));

        Write(Prompt);
        string before = File.ReadAllText(_file);
        File.SetAttributes(_file, FileAttributes.ReadOnly);
        Assert.False(_discovery.Rename(_id, "read only"));
        File.SetAttributes(_file, FileAttributes.Normal);
        using (new FileStream(_file, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            Assert.False(_discovery.Rename(_id, "locked"));
        }

        Assert.Equal(before, File.ReadAllText(_file));

        // A junction can point at any folder on the PC, so it is not a project folder.
        var id = Guid.NewGuid();
        string outside = Path.Combine(_home.CreateSubdirectory("outside").FullName, $"{id:D}.jsonl");
        File.WriteAllText(outside, Prompt + "\n");
        string link = Path.Combine(_home.FullName, "projects", "link");
        using (var process = Process.Start(new ProcessStartInfo("cmd.exe", ["/c", "mklink", "/J", link, Path.GetDirectoryName(outside)!])
        {
            CreateNoWindow = true, RedirectStandardOutput = true,
        })!)
        {
            process.WaitForExit();
            Assert.Equal(0, process.ExitCode);
        }

        try
        {
            Assert.True(File.Exists(Path.Combine(link, Path.GetFileName(outside))));
            Assert.False(_discovery.Rename(id, "outside"));
            Assert.Equal(Prompt + "\n", File.ReadAllText(outside));
        }
        finally
        {
            Directory.Delete(link);
        }
    }

    private void Write(params string[] rows) => File.WriteAllText(_file, string.Join('\n', rows) + "\n", new UTF8Encoding(false));
}

public sealed partial class WssIntegrationTests
{
    [Theory]
    [InlineData(null, "Named in Claude")]
    [InlineData("Older card title", "Named in Claude")]
    public async Task ResumePrefersAChosenNameOverTheFolderName(string? title, string expected)
    {
        var claudeSessionId = Guid.NewGuid();
        await using var host = await TestHost.StartAsync(CmdReader, store => store.Save(new SessionItem(Guid.NewGuid(), claudeSessionId,
            title ?? "fixture", @"C:\fixture", "", false, "managed", "completed", DateTimeOffset.UtcNow, DateTimeOffset.UtcNow,
            null, null, null, null, 120, 30, 0)));
        string cwd = host.DirectoryPath;
        File.WriteAllText(Path.Combine(Directory.CreateDirectory(Path.Combine(cwd, "projects", "test")).FullName, $"{claudeSessionId:D}.jsonl"),
            JsonSerializer.Serialize(new { type = "user", cwd, message = new { content = "prompt" } }) + "\n" +
            """{"type":"custom-title","customTitle":"Named in Claude"}""" + "\n");
        using var desktop = await host.DesktopAsync();
        await desktop.SendAsync(new { t = "resume", id = "resume", cwd, claudeSessionId });
        Assert.Equal(expected, (await desktop.ExpectAsync("session_update")).Field("item").Text("title"));
    }

    [Fact]
    public async Task SessionNamesApplyOnlyWhereTheUserAsked()
    {
        await using var host = await TestHost.StartAsync(CmdReader);
        var claudeSessionId = Guid.NewGuid();
        string cwd = host.DirectoryPath;
        string file = Path.Combine(Directory.CreateDirectory(Path.Combine(cwd, "projects", "test")).FullName, $"{claudeSessionId:D}.jsonl");
        string original = JsonSerializer.Serialize(new { type = "user", cwd, message = new { content = "prompt" } }) + "\n" +
            """{"type":"ai-title","aiTitle":"Suggested"}""" + "\n";
        File.WriteAllText(file, original);
        using var desktop = await host.DesktopAsync();
        Assert.Contains("session_names", desktop.Auth.Field("capabilities").EnumerateArray().Select(c => c.GetString()));
        await desktop.SendAsync(new { t = "resume", id = "resume", cwd, claudeSessionId });
        var item = (await desktop.ExpectAsync("session_update")).Field("item");
        Assert.Equal("Suggested", item.Text("title"));
        var sid = item.Field("sid").GetGuid();

        // Temporary: shown, never saved, and cleared by an empty value.
        await AssertNamedAsync("temporary", " Quick ", "Quick", saved: "Suggested");
        await desktop.SendAsync(new { t = "list" });
        item = (await desktop.ExpectAsync("sessions")).Field("items")[0];
        Assert.Equal("Quick", item.Text("title"));
        Assert.Equal("Suggested", item.Text("savedTitle"));
        Assert.Equal("Suggested", Stored());
        await AssertNamedAsync("temporary", "", "Suggested");

        // DERMINAL only: saved here and replaces the temporary name. Claude's file stays as it was.
        await AssertNamedAsync("temporary", "Quick", "Quick", saved: "Suggested");
        await AssertNamedAsync("derminal", "Mine", "Mine");
        Assert.Equal("Mine", Stored());
        Assert.Equal(original, File.ReadAllText(file));

        // A client that predates scopes also replaces the temporary name.
        await AssertNamedAsync("temporary", "Quick", "Quick", saved: "Mine");
        await AssertNamedAsync(null, "Older", "Older");

        // Everywhere: also names Claude's conversation.
        await AssertNamedAsync("claude", "Shared", "Shared");
        Assert.Equal("Shared", Stored());
        Assert.StartsWith(original, File.ReadAllText(file), StringComparison.Ordinal);
        Assert.Equal("Shared", new ClaudeDiscovery(cwd).Find(claudeSessionId)?.Title);

        foreach (var (scope, value) in new[] { ("derminal", " "), ("claude", ""), ("claude", "a\u001b[2J"), ("temporary", new string('x', 257)), ("other", "name") })
        {
            await desktop.SendAsync(new { t = "rename", sid, scope, value });
            Assert.Equal("invalid_value", (await desktop.ExpectAsync("error")).Text("reason"));
        }

        using var viewer = await host.AuthenticateAsync(await host.PairAsync(desktop, await host.OfferAsync(desktop), readOnly: true));
        await viewer.SendAsync(new { t = "rename", sid, scope = "claude", value = "phone" });
        Assert.Equal("read_only", (await viewer.ExpectAsync("error")).Text("reason"));

        // Claude's file cannot be named: DERMINAL keeps its name too, and no file appears.
        File.Delete(file);
        await desktop.SendAsync(new { t = "rename", sid, scope = "claude", value = "Lost" });
        Assert.Equal("claude_name_unavailable", (await desktop.ExpectAsync("error")).Text("reason"));
        Assert.False(File.Exists(file));
        Assert.Equal("Shared", Assert.Single(host.Sessions.List()).Title);

        // The name belongs to the conversation, even after Claude writes a lot more and the card is closed.
        File.WriteAllText(file, original + new string(' ', 100_000) + "\n");
        Assert.Null(new ClaudeDiscovery(cwd).Find(claudeSessionId)?.Title);
        await desktop.SendAsync(new { t = "close", sid, force = true });
        await desktop.ExpectAsync("session_removed");
        Assert.Equal("Shared", Assert.Single(host.Sessions.Discover().Resumable).Title);
        sid = await ResumeAsync("Shared");
        await AssertNamedAsync("derminal", "Only here", "Only here");
        await desktop.SendAsync(new { t = "close", sid, force = true });
        await desktop.ExpectAsync("session_removed");
        Assert.Equal("Only here", Assert.Single(host.Sessions.Discover().Resumable).Title);
        sid = await ResumeAsync("Only here");
        await AssertNamedAsync("claude", "Shared", "Shared");

        // A temporary name ends with the session.
        await AssertNamedAsync("temporary", "Quick", "Quick", saved: "Shared");
        await host.Sessions.StopAsync();
        item = (await desktop.ExpectAsync("session_update", message => message.Field("item").Text("status") == "disconnected")).Field("item");
        Assert.Equal("Shared", item.Text("title"));
        Assert.Null(item.Text("savedTitle"));
        await desktop.SendAsync(new { t = "rename", sid, scope = "temporary", value = "Late" });
        Assert.Equal("not_running", (await desktop.ExpectAsync("error")).Text("reason"));

        // A name typed in Claude after "Everywhere" is newer than the one DERMINAL kept.
        File.AppendAllText(file, """{"type":"custom-title","customTitle":"Later"}""" + "\n");
        Assert.Equal("Later", Assert.Single(host.Sessions.Discover().Resumable).Title);

        async Task<Guid> ResumeAsync(string title)
        {
            await desktop.SendAsync(new { t = "resume", id = "again", cwd, claudeSessionId });
            var resumed = (await desktop.ExpectAsync("session_update")).Field("item");
            Assert.Equal(title, resumed.Text("title"));
            return resumed.Field("sid").GetGuid();
        }

        string Stored()
        {
            using var store = new HostStore(Path.Combine(cwd, "derminal.db"));
            return Assert.Single(store.Sessions()).Title;
        }

        async Task AssertNamedAsync(string? scope, string value, string title, string? saved = null)
        {
            await desktop.SendAsync(scope is null ? new { t = "rename", sid, value } : new { t = "rename", sid, value, scope });
            var named = (await desktop.ExpectAsync("session_update", message => message.Field("item").Text("title") == title)).Field("item");
            Assert.Equal(saved, named.Text("savedTitle"));
        }
    }
}
