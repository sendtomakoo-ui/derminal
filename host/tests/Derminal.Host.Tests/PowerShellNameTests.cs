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
        Assert.Equal("Mine", Assert.Single(_sessions.List()).Title);
        _sessions.Hook(_sid, "SessionEnd", JsonSerializer.SerializeToElement(new { session_id = _id }));
        Assert.Equal("Other", Assert.Single(_sessions.Discover().Resumable).Title);
    }

    [Theory]
    [InlineData("startup")]
    [InlineData("resume")]
    public void UnrelatedConversationKeepsCardTextButDoesNotInheritTheName(string source)
    {
        var first = Guid.NewGuid();
        Start(first, "startup");
        Assert.Null(_sessions.Rename(_client, _sid, "Mine", "derminal"));
        _sessions.Hook(_sid, "SessionEnd", JsonSerializer.SerializeToElement(new { session_id = first }));
        Transcript(_id, """{"type":"ai-title","aiTitle":"Suggestion"}""");
        Start(_id, source);
        Assert.Equal("Mine", Assert.Single(_sessions.List()).Title);
        Assert.DoesNotContain(_id, _store.Names().Keys);
        Start(Guid.NewGuid(), "clear");
        Assert.Equal(first, Assert.Single(_store.Names()).Key);
    }

    [Fact]
    public void ClaudeOnlyTitleDoesNotBecomeAStoredNameAfterClear()
    {
        Transcript(_id, """{"type":"custom-title","customTitle":"Only in Claude"}""");
        Start(_id, "resume");
        Assert.Equal("Only in Claude", Assert.Single(_sessions.List()).Title);
        Start(Guid.NewGuid(), "clear");
        Assert.Empty(_store.Names());
    }

    [Fact]
    public void SharedNameStaysSharedAfterClear()
    {
        var first = Guid.NewGuid();
        Transcript(first, "");
        Start(first, "startup");
        Assert.Null(_sessions.Rename(_client, _sid, "X", "claude"));
        Start(_id, "clear");
        Transcript(_id, """{"type":"custom-title","customTitle":"Y"}""");
        _sessions.Hook(_sid, "SessionEnd", JsonSerializer.SerializeToElement(new { session_id = _id }));
        Assert.Equal("Y", _sessions.Discover().Resumable.Single(item => item.ClaudeSessionId == _id).Title);
        Assert.Equal("Y", Resume());
        Assert.Equal(("X", false), _store.Names()[_id]);
    }

    [Fact]
    public void AutomaticCardUsesSuggestionButKeepsItsTitleWhenNoneExists()
    {
        string initial = Assert.Single(_sessions.List()).Title;
        Start(Guid.NewGuid(), "startup");
        Start(Guid.NewGuid(), "resume");
        Assert.Equal(initial, Assert.Single(_sessions.List()).Title);
        Transcript(_id, """{"type":"ai-title","aiTitle":"Other"}""");
        Start(_id, "resume");
        Assert.Equal("Other", Assert.Single(_sessions.List()).Title);
        Assert.Empty(_store.Names());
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
