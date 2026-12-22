using System.Reflection;
using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class ResumeCardTests : IDisposable
{
    private readonly DirectoryInfo _root = Directory.CreateTempSubdirectory("derminal-resume-card-");
    private readonly HostStore _store = new(":memory:");
    private readonly Guid _id = Guid.NewGuid();
    private readonly Guid _old = Guid.NewGuid();
    private readonly ClientIdentity _client = new(Guid.NewGuid(), "local", true, false, "127.0.0.1");

    public ResumeCardTests() => _store.Save(new SessionItem(_old, _id, "Original", _root.FullName, "Group", true, "resumed",
        "completed", DateTimeOffset.UtcNow, DateTimeOffset.UtcNow, 0, null, null, null, 120, 30, 0));

    public void Dispose()
    {
        _store.Dispose();
        _root.Delete(recursive: true);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task OnlyTheRequestedStartReplacesTheOldCard(bool matching)
    {
        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        var sessions = new SessionManager(_store, new HostLog(_root.FullName), (cmd, $"\"{cmd}\" /d /q /k"), new ClaudeDiscovery(_root.FullName));
        try
        {
            var (sid, error) = sessions.Create(_client, _root.FullName, _id, null, null, powerShell: true);
            Assert.Null(error);
            Assert.Contains(sessions.List(), item => item.Sid == _old);
            var shell = sessions.List().Single(item => item.Sid == sid);
            Assert.Equal(("Original", "Group", true), (shell.Title, shell.Group, shell.Pinned));
            sessions.Hook(sid, "SessionStart", JsonSerializer.SerializeToElement(new { session_id = matching ? _id : Guid.NewGuid(), source = "resume" }));
            Assert.Equal(!matching, _store.Sessions().Any(item => item.Sid == _old));
        }
        finally
        {
            await sessions.StopAsync();
        }
    }

    [Fact]
    public async Task WithoutHooksAClaudeChildConfirmsTheResume()
    {
        File.Copy(Path.Combine(Environment.SystemDirectory, "cmd.exe"), Path.Combine(_root.FullName, "claude.exe"));
        string shim = Path.Combine(_root.FullName, "launch.cmd");
        File.WriteAllText(shim, "@\"%~dp0claude.exe\" /d /q /k\r\n");
        var launch = ClaudeCommand.PowerShellArguments(shim, resume: _id);
        string profile = Path.Combine(_root.FullName, "profile.ps1");
        File.WriteAllText(profile, """
            param($Command)
            $env:DERMINAL_HOOK_TOKEN = $null
            while (!(Test-Path go)) { Start-Sleep -Milliseconds 25 }
            & .\claude.exe /d /q /k
            while (!(Test-Path resume)) { Start-Sleep -Milliseconds 25 }
            & ([scriptblock]::Create($Command))
            """);
        launch.CommandLine = launch.CommandLine.Replace("-NoLogo -NoExit", $"-NoProfile -NoExit -File \"{profile}\"", StringComparison.Ordinal);
        var sessions = new SessionManager(_store, new HostLog(_root.FullName), launch, new ClaudeDiscovery(_root.FullName));
        var updates = System.Threading.Channels.Channel.CreateUnbounded<string>();
        sessions.Changed += item => updates.Writer.TryWrite(item.Activity ?? "unknown");
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        async Task WaitFor(string activity)
        {
            while (await updates.Reader.ReadAsync(timeout.Token) != activity) { }
        }
        try
        {
            var (sid, error) = sessions.Create(_client, _root.FullName, _id, null, null, powerShell: true);
            Assert.Null(error);
            Assert.Contains(sessions.List(), item => item.Sid == _old);
            // Injected commands always enable hooks. Model the no-hook installation before letting the child start.
            var field = typeof(SessionManager).GetField("_terminals", BindingFlags.Instance | BindingFlags.NonPublic)!;
            var terminal = ((System.Collections.IDictionary)field.GetValue(sessions)!)[sid]!;
            terminal.GetType().GetField("<HookToken>k__BackingField", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(terminal, Array.Empty<byte>());
            File.WriteAllText(Path.Combine(_root.FullName, "go"), "");
            await WaitFor("claude");
            Assert.Contains(sessions.List(), item => item.Sid == _old);
            Assert.Null(await sessions.InputAsync(_client, sid, Guid.NewGuid(), "exit 0\r"u8.ToArray()));
            await WaitFor("powershell");
            Assert.Equal("session_live", sessions.Create(_client, _root.FullName, _id, null, null).Error);
            File.WriteAllText(Path.Combine(_root.FullName, "resume"), "");
            await WaitFor("claude");
            Assert.Equal(sid, Assert.Single(sessions.List()).Sid);
        }
        finally
        {
            await sessions.StopAsync();
        }
    }
}
