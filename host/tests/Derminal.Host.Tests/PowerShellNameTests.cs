using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class PowerShellNameTests : IAsyncLifetime, IDisposable
{
    private readonly DirectoryInfo _root = Directory.CreateTempSubdirectory("derminal-shell-names-");
    private readonly HostStore _store = new(":memory:");
    private readonly ClientIdentity _client = new(Guid.NewGuid(), "local", true, false, "127.0.0.1");
    private readonly SessionManager _sessions;
    private readonly Guid _id = Guid.NewGuid();
    private readonly Guid _sid;

    public PowerShellNameTests()
    {
        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        _sessions = new(_store, new HostLog(_root.FullName), (cmd, $"\"{cmd}\" /d /q /k"), new ClaudeDiscovery(_root.FullName));
        var created = _sessions.CreatePowerShellClaude(_client, null, null);
        Assert.Null(created.Error);
        _sid = created.Sid;
    }

    public Task InitializeAsync() => Task.CompletedTask;
    public Task DisposeAsync() => _sessions.StopAsync();

    public void Dispose()
    {
        _store.Dispose();
        _root.Delete(recursive: true);
    }

    private void Start(Guid id, string source) => _sessions.Hook(_sid, "SessionStart",
        JsonSerializer.SerializeToElement(new { session_id = id, source, cwd = _root.FullName }));

    private void Transcript(Guid id, string titleRow) => File.WriteAllText(
        Path.Combine(_root.CreateSubdirectory("projects/test").FullName, $"{id:D}.jsonl"),
        JsonSerializer.Serialize(new { type = "user", cwd = _root.FullName, message = new { content = "prompt" } }) + "\n" + titleRow + "\n");

    private string Resume()
    {
        _sessions.Hook(_sid, "SessionEnd", JsonSerializer.SerializeToElement(new { session_id = _id }));
        var (sid, error) = _sessions.Create(_client, _root.FullName, _id, null, null);
        Assert.Null(error);
        return _sessions.List().Single(item => item.Sid == sid).Title;
    }

    [Fact]
    public void ProfileFolderIsAutomaticEvenAfterChangingDirectory()
    {
        Start(_id, "startup");
        Transcript(_id, """{"type":"ai-title","aiTitle":"Suggested"}""");
        Assert.Equal("Suggested", Resume());
    }

    [Fact]
    public void NewerClaudeRenameBeatsTheOldSharedCard()
    {
        Start(_id, "startup");
        Transcript(_id, "");
        Assert.Null(_sessions.Rename(_client, _sid, "A", "claude"));
        Transcript(_id, """{"type":"custom-title","customTitle":"B"}""");
        Assert.Equal("B", Resume());
    }

    [Theory]
    [InlineData("startup")]
    [InlineData("clear")]
    public void ChosenNameFollowsANewConversation(string source)
    {
        if (source == "clear") Start(Guid.NewGuid(), "startup");
        Assert.Null(_sessions.Rename(_client, _sid, "Mine", "derminal"));
        Assert.Null(_sessions.Rename(_client, _sid, "Temporary", "temporary"));
        Start(_id, source);
        Assert.True(_store.Names().TryGetValue(_id, out var name));
        Assert.Equal(("Mine", true), name);
    }

    [Fact]
    public void ResumeDoesNotInheritAnotherConversationsName()
    {
        Assert.Null(_sessions.Rename(_client, _sid, "Mine", "derminal"));
        Transcript(_id, """{"type":"ai-title","aiTitle":"Other"}""");
        Start(_id, "resume");
        Assert.DoesNotContain(_id, _store.Names().Keys);
        Assert.Equal("Other", Resume());
    }

    [Fact]
    public void NeverReplaceExistingNamesOrSaveAnAutomaticOne()
    {
        Start(_id, "startup");
        Assert.Empty(_store.Names());
        Assert.Null(_sessions.Rename(_client, _sid, "Mine", "derminal"));
        var next = Guid.NewGuid();
        _store.SaveName(next, "Existing", local: false);
        Start(next, "clear");
        Assert.Equal(("Existing", false), _store.Names()[next]);
    }
}
