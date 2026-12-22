using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class ResumeTests : IAsyncLifetime, IDisposable
{
    private readonly SessionManager _sessions;
    private readonly DirectoryInfo _root = Directory.CreateTempSubdirectory("derminal-resume-");
    private readonly HostStore _store = new(":memory:");
    private readonly Guid _id = Guid.NewGuid();
    private readonly ClientIdentity _desktop = new(Guid.NewGuid(), "local", true, false, "127.0.0.1");
    private readonly ClientIdentity _phone = new(Guid.NewGuid(), Guid.NewGuid().ToString(), false, false, "127.0.0.1");

    public ResumeTests()
    {
        string cwd = _root.FullName;
        _store.Save(_store.Settings() with { ApprovedDirs = [cwd] });
        var project = _root.CreateSubdirectory("projects/test");
        File.WriteAllText(Path.Combine(project.FullName, $"{_id:D}.jsonl"),
            JsonSerializer.Serialize(new { type = "user", cwd, message = new { content = "prompt" } }));
        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        _sessions = new(_store, new HostLog(cwd), (cmd, $"\"{cmd}\" /d /q /k"), new ClaudeDiscovery(cwd));
    }

    public Task InitializeAsync() => Task.CompletedTask;

    public Task DisposeAsync() => _sessions.StopAsync();

    public void Dispose()
    {
        _store.Dispose();
        _root.Delete(recursive: true);
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(false, true)]
    [InlineData(true, false)]
    [InlineData(true, true)]
    public async Task OnlyOneDeviceCanResume(bool desktopShell, bool phoneShell)
    {
        var start = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        async Task<(Guid Sid, string? Error)> Resume(ClientIdentity client, bool shell)
        {
            await start.Task;
            return _sessions.Create(client, _root.FullName, _id, null, null, shell);
        }

        var requests = Task.WhenAll(Resume(_desktop, desktopShell), Resume(_phone, phoneShell));
        start.SetResult();
        var results = await requests.WaitAsync(TimeSpan.FromSeconds(10));
        var winner = Assert.Single(results, result => result.Error is null);
        Assert.Single(results, result => result.Error == "session_live");
        Assert.Equal(winner.Sid, Assert.Single(_sessions.List()).Sid);
        Assert.Empty(_sessions.Discover().Resumable);

        var exited = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        _sessions.Changed += item => { if (item.Status == "completed") exited.TrySetResult(); };
        var owner = results[0].Sid == winner.Sid ? _desktop : _phone;
        Assert.Null(await _sessions.InputAsync(owner, winner.Sid, Guid.NewGuid(), "exit 0\r"u8.ToArray()));
        await exited.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(_id, Assert.Single(_sessions.Discover().Resumable).ClaudeSessionId);
    }

    [Fact]
    public void NeitherModeCanResumeAnExternalConversation()
    {
        int pid = Environment.ProcessId;
        string registry = _root.CreateSubdirectory("sessions").FullName;
        File.WriteAllText(Path.Combine(registry, $"{pid}.json"), JsonSerializer.Serialize(new { pid, sessionId = _id, cwd = _root.FullName }));
        Assert.Equal("session_live", _sessions.Create(_desktop, _root.FullName, _id, null, null).Error);
        Assert.Equal("session_live", _sessions.Create(_phone, _root.FullName, _id, null, null, powerShell: true).Error);
        Assert.Empty(_sessions.List());
    }

    [Fact]
    public async Task SlowProfileCannotOpenTheSameConversationTwice()
    {
        // Hold the profile until the host has polled a childless shell and the phone has tried to resume.
        string shim = Path.Combine(_root.FullName, "stand-in.cmd");
        File.WriteAllText(shim, "@>\"%DERMINAL_SID%.tmp\" echo %1 %2\r\n@ren %DERMINAL_SID%.tmp *.opened\r\n@exit /b 17\r\n");
        var launch = ClaudeCommand.PowerShellArguments(shim, resume: _id);
        launch.CommandLine = launch.CommandLine.Replace("-NoLogo -NoExit -Command \"",
            "-NoProfile -NoLogo -NoExit -Command \"while (!(Test-Path go)) { Start-Sleep -Milliseconds 25 }; ", StringComparison.Ordinal);
        var sessions = new SessionManager(_store, new HostLog(_root.FullName), launch, new ClaudeDiscovery(_root.FullName));
        var polled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        sessions.Changed += item => { if (item.Activity == "powershell") polled.TrySetResult(); };
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        try
        {
            Assert.Null(sessions.Create(_desktop, _root.FullName, _id, null, null, powerShell: true).Error);
            await polled.Task.WaitAsync(timeout.Token);
            Assert.Null(Assert.Single(sessions.List()).ClaudeSessionId);
            var second = sessions.Create(_phone, _root.FullName, _id, null, null, powerShell: true);
            File.WriteAllText(Path.Combine(_root.FullName, "go"), "");
            while (_root.GetFiles("*.opened").Length < sessions.List().Length)
            {
                await Task.Delay(25, timeout.Token);
            }

            Assert.All(_root.GetFiles("*.opened"), file => Assert.Equal($"--resume {_id:D}", File.ReadAllText(file.FullName).Trim()));
            Assert.Single(_root.GetFiles("*.opened"));
            Assert.Equal("session_live", second.Error);

            // The failed launch never sent a hook or appeared in a process poll. The shell stays open.
            while (sessions.Discover().Resumable.Length == 0)
            {
                await Task.Delay(25, timeout.Token);
            }

            Assert.Null(sessions.Create(_phone, _root.FullName, _id, null, null).Error);
        }
        finally
        {
            await sessions.StopAsync();
        }
    }
}
