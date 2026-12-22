using System.Text;
using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class SessionHookTests : IAsyncLifetime, IDisposable
{
    private readonly DirectoryInfo _root = Directory.CreateTempSubdirectory("derminal-hooks-");
    private readonly HostStore _store = new(":memory:");
    private readonly ClientIdentity _client = new(Guid.NewGuid(), "local", true, false, "127.0.0.1");
    private readonly SessionManager _sessions;

    public SessionHookTests()
    {
        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        _sessions = new(_store, new HostLog(_root.FullName), (cmd, $"\"{cmd}\" /d /q /k"), new ClaudeDiscovery(_root.FullName));
    }

    public Task InitializeAsync() => Task.CompletedTask;

    public Task DisposeAsync() => _sessions.StopAsync();

    public void Dispose()
    {
        _store.Dispose();
        _root.Delete(recursive: true);
    }

    [Fact]
    public void ShellStartTracksFolderTranscriptAndReplacementsUntilMatchingEnd()
    {
        var (sid, error) = _sessions.CreatePowerShellClaude(_client, null, null);
        Assert.Null(error);
        var id = Guid.NewGuid();
        string transcript = Path.Combine(_root.FullName, $"{id:D}.jsonl");
        File.WriteAllText(transcript, """{"type":"assistant","message":{"id":"m","model":"sample","usage":{"input_tokens":3}}}""" + "\n");
        var first = JsonSerializer.SerializeToElement(new { session_id = id, cwd = _root.FullName, transcript_path = transcript });
        _sessions.Hook(sid, "UserPromptSubmit", first);
        Assert.Null(Item().ClaudeSessionId);
        _sessions.Hook(sid, "SessionStart", first);
        Assert.Equal(id, Item().ClaudeSessionId);
        Assert.Equal(_root.FullName, Item().Cwd);
        _sessions.RefreshTranscripts();
        Assert.Equal("sample", Item().Model);
        Assert.Equal(3, Item().Usage?.Input);
        _sessions.Hook(sid, "Stop", first);
        _sessions.Hook(sid, "SessionStart", JsonSerializer.SerializeToElement(new { session_id = id, source = "compact" }));
        Assert.Equal("waiting", Item().Status);
        var nextId = Guid.NewGuid();
        var second = JsonSerializer.SerializeToElement(new { session_id = nextId, cwd = Path.Combine(_root.FullName, "missing") });
        _sessions.Hook(sid, "SessionStart", second);
        Assert.Null(Item().Model);
        Assert.Null(Item().Usage);
        Assert.Equal(_root.FullName, Item().Cwd);
        _sessions.Hook(sid, "UserPromptSubmit", second);
        _sessions.Hook(sid, "SessionEnd", first);
        Assert.Equal("working", Item().Status);
        Assert.Equal("session_live", _sessions.Create(_client, _root.FullName, nextId, null, null).Error);
        _sessions.Hook(sid, "SessionEnd", second);
        _sessions.Hook(sid, "Stop", second); // a late async hook must not re-open the prompt
        Assert.Equal("running", Item().Status);
        Assert.Equal(nextId, Item().ClaudeSessionId);
        Assert.Null(_sessions.Create(_client, _root.FullName, nextId, null, null).Error);
        Assert.Equal(2, _sessions.List().Length);
    }

    [Fact]
    public void ToolCompletionInterruptAndParallelEventsRespectPendingPrompts()
    {
        var (sid, error) = _sessions.Create(_client, _root.FullName, null, null, null);
        Assert.Null(error);
        var id = Item().ClaudeSessionId;
        void Check(string name, string expected, string? notification = null, string? agent = null)
        {
            _sessions.Hook(sid, name, JsonSerializer.SerializeToElement(new { session_id = id, notification_type = notification, agent_id = agent }));
            Assert.Equal(expected, Item().Status);
        }

        Check("SessionStart", "running");
        Check("PermissionRequest", "approval");
        Check("PreToolUse", "approval");
        Check("PostToolUse", "working");
        Check("SessionEnd", "working");
        Check("Notification", "approval", "permission_prompt");
        Check("PostToolUseFailure", "working");
        Check("Interrupt", "waiting");
        Check("PreToolUse", "waiting", agent: "subagent");
        Check("PostToolUse", "waiting", agent: "subagent");
        Check("PostToolUseFailure", "waiting", agent: "subagent");
        Check("PreToolUse", "working");
        Check("StopFailure", "waiting");
        Check("UserPromptSubmit", "working");
        Check("Notification", "waiting", "elicitation_dialog");
        Check("UserPromptSubmit", "working");
        Check("Notification", "waiting", "elicitation_url_dialog");
    }

    [Fact]
    public async Task OnlyAcceptedControllerChoicesClearApproval()
    {
        var (sid, error) = _sessions.Create(_client, _root.FullName, null, null, null);
        Assert.Null(error);
        var payload = JsonSerializer.SerializeToElement(new { session_id = Item().ClaudeSessionId });
        _sessions.Hook(sid, "Notification", JsonSerializer.SerializeToElement(new { session_id = Item().ClaudeSessionId, notification_type = "permission_prompt" }));
        var viewer = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
        Assert.Equal("not_controller", await _sessions.InputAsync(viewer, sid, Guid.NewGuid(), "1"u8.ToArray()));
        foreach (string data in new[] { "0", "10", "a\r", "\u001b[A" })
        {
            Assert.Null(await _sessions.InputAsync(_client, sid, Guid.NewGuid(), Encoding.UTF8.GetBytes(data)));
            Assert.Equal("approval", Item().Status);
        }

        foreach (string data in new[] { "1", "9\r", "\r" })
        {
            Assert.Null(await _sessions.InputAsync(_client, sid, Guid.NewGuid(), Encoding.UTF8.GetBytes(data)));
            Assert.Equal("working", Item().Status);
            _sessions.Hook(sid, "PermissionRequest", payload);
            Assert.Equal("approval", Item().Status);
        }
    }

    [Theory]
    [InlineData("\r", "working")]
    [InlineData("\u001b", "waiting")]
    public async Task ReplayedInputCannotDismissAnotherPrompt(string choice, string status)
    {
        var (sid, error) = _sessions.Create(_client, _root.FullName, null, null, null);
        Assert.Null(error);
        var payload = JsonSerializer.SerializeToElement(new { session_id = Item().ClaudeSessionId });
        var id = Guid.NewGuid();
        var data = Encoding.UTF8.GetBytes(choice);
        _sessions.Hook(sid, "PermissionRequest", payload);
        Assert.Null(await _sessions.InputAsync(_client, sid, id, data));
        Assert.Equal(status, Item().Status);
        _sessions.Hook(sid, "PermissionRequest", payload);
        Assert.Null(await _sessions.InputAsync(_client, sid, id, data));
        Assert.Equal("approval", Item().Status);
    }

    [Fact]
    public async Task FailedShellResumeReleasesReservationWithoutClosingShell()
    {
        string shim = Path.Combine(_root.FullName, "exit.cmd");
        File.WriteAllText(shim, "@echo failed>\"%~dp0ended.txt\"\r\n@exit /b 17\r\n");
        var id = Guid.NewGuid();
        var launch = ClaudeCommand.PowerShellArguments(shim, resume: id);
        launch.CommandLine = launch.CommandLine.Replace("-NoLogo", "-NoProfile -NoLogo", StringComparison.Ordinal);
        var sessions = new SessionManager(_store, new HostLog(_root.FullName), launch, new ClaudeDiscovery(_root.FullName));
        var returned = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        sessions.Changed += item => { if (item.Activity == "powershell") returned.TrySetResult(); };
        try
        {
            Assert.Null(sessions.Create(_client, _root.FullName, id, null, null, powerShell: true).Error);
            await returned.Task.WaitAsync(TimeSpan.FromSeconds(10));
            Assert.True(File.Exists(Path.Combine(_root.FullName, "ended.txt")));
            Assert.Null(sessions.Create(_client, _root.FullName, id, null, null, powerShell: true).Error);
            Assert.Equal(2, sessions.List().Length);
        }
        finally
        {
            await sessions.StopAsync();
        }
    }

    [Fact]
    public async Task ResumingAnExitedConversationReplacesTheOldRow()
    {
        var (sid, error) = _sessions.Create(_client, _root.FullName, null, "original", null);
        Assert.Null(error);
        var id = Item().ClaudeSessionId;
        var exited = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        _sessions.Changed += item => { if (item.Status == "completed") exited.TrySetResult(); };
        Assert.Null(await _sessions.InputAsync(_client, sid, Guid.NewGuid(), "exit 0\r"u8.ToArray()));
        await exited.Task.WaitAsync(TimeSpan.FromSeconds(10));
        var resumed = _sessions.Create(_client, _root.FullName, id, null, null);
        Assert.Null(resumed.Error);
        Assert.Equal(resumed.Sid, Item().Sid);
        Assert.Equal("original", Assert.Single(_store.Sessions()).Title);
    }

    private SessionItem Item() => Assert.Single(_sessions.List());
}
