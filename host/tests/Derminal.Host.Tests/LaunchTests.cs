namespace Derminal.Host.Tests;

public sealed class LaunchTests
{
    [Theory]
    [InlineData("claude.cmd")]
    [InlineData("claude.bat")]
    public async Task CommandShimCannotRunNodeFromTheWorkingDirectory(string fileName)
    {
        var root = Directory.CreateTempSubdirectory("derminal-node-");
        try
        {
            string cwd = root.CreateSubdirectory("project").FullName;
            File.Copy(Path.Combine(Environment.SystemDirectory, "cmd.exe"), Path.Combine(cwd, "node.exe"));
            string shim = Path.Combine(root.FullName, fileName);
            File.WriteAllText(shim, "@set PATH=%SystemRoot%\\System32\r\n@node /d /c exit 42\r\n@exit /b %errorlevel%\r\n");
            var command = ClaudeCommand.Arguments(shim, Guid.NewGuid(), false, "hooks.json");
            await using var pty = ConPty.Start(command.Executable, command.CommandLine, cwd, ClaudeCommand.EnvironmentBlock(claude: shim),
                120, 30, static (_, _) => { });
            Assert.Equal(9009, await pty.Exited.WaitAsync(TimeSpan.FromSeconds(10)));
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }

    [Fact]
    public void NativeLaunchPreservesInheritedSearchPolicy()
    {
        const string variable = "NoDefaultCurrentDirectoryInExePath";
        var inherited = Environment.GetEnvironmentVariable(variable);
        var policy = ClaudeCommand.EnvironmentBlock(claude: "claude.exe").Split('\0').SingleOrDefault(entry =>
            entry.StartsWith(variable + "=", StringComparison.OrdinalIgnoreCase));
        Assert.Equal(inherited, policy?[(variable.Length + 1)..]);
    }

    [Fact]
    public void UnapprovedDirectoriesAreIndistinguishableEvenWhenMissing()
    {
        using var store = new HostStore(":memory:");
        var sessions = new SessionManager(store, new HostLog(Path.GetTempPath()), ("missing.exe", "missing.exe"));
        var remote = new ClientIdentity(Guid.NewGuid(), "remote", false, false, "100.64.1.1");
        Assert.Equal("cwd_not_approved", sessions.Create(remote, Path.GetTempPath(), null, null, null).Error);
        string missing = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("D"));
        Assert.Equal("cwd_not_approved", sessions.Create(remote, missing, null, null, null).Error);
        Assert.Equal("cwd_not_approved", sessions.Create(remote, @"\\localhost\missing-share", null, null, null).Error);
    }

    [Fact]
    public void FailedLaunchLeavesNoSession()
    {
        var root = Directory.CreateTempSubdirectory("derminal-launch-");
        try
        {
            string missing = Path.Combine(root.FullName, "missing.exe");
            using var store = new HostStore(":memory:");
            var sessions = new SessionManager(store, new HostLog(root.FullName), (missing, missing));
            var local = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
            Assert.Equal("claude_launch_failed", sessions.Create(local, root.FullName, null, null, null).Error);
            Assert.Empty(sessions.List());
            Assert.Empty(store.Sessions());
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }
}

// Changes this process's PATH, so it cannot overlap tests that look for Claude.
[CollectionDefinition(nameof(PathTests), DisableParallelization = true)]
[Collection(nameof(PathTests))]
public sealed class PathTests
{
    [Fact]
    public async Task PowerShellResumeThroughCommandShimRefusesNetworkFolder()
    {
        var root = Directory.CreateTempSubdirectory("derminal-unc-");
        string? path = Environment.GetEnvironmentVariable("PATH");
        using var store = new HostStore(":memory:");
        var sessions = new SessionManager(store, new HostLog(root.FullName), discovery: new ClaudeDiscovery(root.FullName));
        try
        {
            File.WriteAllText(Path.Combine(root.FullName, "claude.cmd"), "@exit /b 0\r\n");
            Environment.SetEnvironmentVariable("PATH", root.FullName + Path.PathSeparator + path);
            string share = $@"\\localhost\{root.FullName[0]}$\{root.FullName[3..]}";
            Assert.True(Directory.Exists(share), "This test needs the local administrative share.");
            var local = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
            Assert.Equal("cmd_requires_local_cwd", sessions.Create(local, share, Guid.NewGuid(), null, null, powerShell: true).Error);
            Assert.Empty(sessions.List());
        }
        finally
        {
            Environment.SetEnvironmentVariable("PATH", path);
            await sessions.StopAsync();
            root.Delete(recursive: true);
        }
    }
}
