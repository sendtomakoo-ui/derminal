using System.IO.Pipes;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;

namespace Derminal.Host.Tests;

[CollectionDefinition("Process standard handles", DisableParallelization = true)]
public sealed class ProcessStandardHandles;

[Collection("Process standard handles")]
public sealed partial class ConPtyTests
{
    [Fact]
    public async Task ChildUsesPtyStandardStreamsWhenParentIsRedirected()
    {
        var directory = Directory.CreateTempSubdirectory("derminal-pty-");
        try
        {
            const string script = """
                $streams = @([Console]::IsInputRedirected, [Console]::IsOutputRedirected, [Console]::IsErrorRedirected) -join ','
                [IO.File]::WriteAllText([IO.Path]::GetFullPath('streams.txt'), $streams)
                if ($streams -ne 'False,False,False') { exit 42 }
                [Console]::WriteLine('PTY_STDOUT')
                [Console]::Error.WriteLine('PTY_STDERR')
                if ([Console]::ReadLine() -ne 'fixture input') { exit 43 }
                exit 0
                """;
            string executable = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
            string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
            var ring = new ByteRing(4096);
            int exit;
            await using (var pty = StartWithRedirectedParent(executable,
                $"\"{executable}\" -NoProfile -NonInteractive -EncodedCommand {encoded}", directory.FullName, ring))
            {
                var result = await pty.WriteAsync(Guid.NewGuid(), "fixture input\r"u8.ToArray(), static () => true)
                    .WaitAsync(TimeSpan.FromSeconds(10));
                Assert.Null(result.Error);
                Assert.True(result.Written);
                exit = await pty.Exited.WaitAsync(TimeSpan.FromSeconds(10));
            }

            Assert.Equal("False,False,False", await File.ReadAllTextAsync(Path.Combine(directory.FullName, "streams.txt")));
            Assert.Equal(0, exit);
            string output = Encoding.UTF8.GetString(ring.Read(0, 4096).Data);
            Assert.Contains("PTY_STDOUT", output, StringComparison.Ordinal);
            Assert.Contains("PTY_STDERR", output, StringComparison.Ordinal);
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    [Fact]
    public async Task PowerShellSurvivesClaudeExitAndDetectsRelaunchInTheSameTerminal()
    {
        var directory = Directory.CreateTempSubdirectory("derminal-shell-");
        try
        {
            // A blocking console program, launched through a shim just like an npm installation.
            File.Copy(Path.Combine(Environment.SystemDirectory, "cmd.exe"), Path.Combine(directory.FullName, "claude.exe"));
            string shim = Path.Combine(directory.FullName, "O'Brien Claude.cmd");
            File.WriteAllText(shim, """
                @echo off
                if not defined DERMINAL_HOOK_TOKEN exit /b 42
                if not defined DERMINAL_SID exit /b 42
                if not defined DERMINAL_HOOK_PORT exit /b 42
                "%~dp0claude.exe" /d /q /c "set /p reply= <CONIN$"
                """);
            using var store = new HostStore(":memory:");
            var sessions = new SessionManager(store, new HostLog(directory.FullName), ClaudeCommand.PowerShellArguments(shim));
            var client = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
            var updates = Channel.CreateUnbounded<SessionItem>();
            sessions.Changed += item => updates.Writer.TryWrite(item);
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(40));
            try
            {
                var (sid, error) = sessions.CreatePowerShellClaude(client, "shell", "test");
                Assert.Null(error);
                var created = await updates.Reader.ReadAsync(timeout.Token);
                Assert.Equal("powershell", created.Kind);
                Assert.Equal("unknown", created.Activity);
                Assert.Null(created.ClaudeSessionId);
                Assert.Equal(ApprovedDirectory.Resolve(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)), created.Cwd);

                // A slow profile may finish loading after the first process poll.
                var first = await updates.Reader.ReadAsync(timeout.Token);
                if (first.Activity == "powershell")
                {
                    first = await updates.Reader.ReadAsync(timeout.Token);
                }

                Assert.Equal("claude", first.Activity);
                var id = Guid.NewGuid();
                var payload = JsonSerializer.SerializeToElement(new { session_id = id });
                sessions.Hook(sid, "SessionStart", payload);
                Assert.Equal(id, (await updates.Reader.ReadAsync(timeout.Token)).ClaudeSessionId);
                sessions.Hook(sid, "PermissionRequest", payload);
                Assert.Equal("approval", (await updates.Reader.ReadAsync(timeout.Token)).Status);
                await Input("done");
                var prompt = await updates.Reader.ReadAsync(timeout.Token);
                Assert.Equal("powershell", prompt.Activity);
                Assert.Equal("running", prompt.Status);
                Assert.Equal(id, prompt.ClaudeSessionId);
                Assert.True(HookStatus.IsLive(prompt.Status));
                Assert.Equal(sid, prompt.Sid);
                await Input("& '" + shim.Replace("'", "''", StringComparison.Ordinal) + "'");
                Assert.Equal("claude", (await updates.Reader.ReadAsync(timeout.Token)).Activity);
                await Input("done");
                Assert.Equal("powershell", (await updates.Reader.ReadAsync(timeout.Token)).Activity);
                await Input("exit 0");
                var ended = await updates.Reader.ReadAsync(timeout.Token);
                Assert.Equal("completed", ended.Status);
                Assert.Null(ended.Activity);

                async Task Input(string line) => Assert.Null(await sessions.InputAsync(client, sid, Guid.NewGuid(),
                    Encoding.UTF8.GetBytes(line + "\r")).WaitAsync(timeout.Token));
            }
            finally
            {
                await sessions.StopAsync();
            }
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    [Fact]
    public async Task StopClearsLiveTerminalHookToken()
    {
        using var store = new HostStore(":memory:");
        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        var sessions = new SessionManager(store, new HostLog(Path.GetTempPath()),
            (cmd, $"\"{cmd}\" /D /Q /C \"set /p reply= <CONIN$\""));
        var client = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
        var (sid, error) = sessions.Create(client, Path.GetTempPath(), null, null, null);
        Assert.Null(error);
        byte[] token;
        try
        {
            // Hold the original buffer: rejecting a hook alone does not prove it was wiped.
            var field = typeof(SessionManager).GetField("_terminals", BindingFlags.Instance | BindingFlags.NonPublic)!;
            var terminal = ((System.Collections.IDictionary)field.GetValue(sessions)!)[sid]!;
            token = (byte[])terminal.GetType().GetProperty("HookToken")!.GetValue(terminal)!;
            Assert.True(token.AsSpan().ContainsAnyExcept((byte)0));
        }
        finally
        {
            await sessions.StopAsync();
        }

        Assert.False(token.AsSpan().ContainsAnyExcept((byte)0));
        Assert.False(sessions.HookAllowed(sid, new string('\0', token.Length)));
    }

    [Theory]
    [InlineData(true, "final", 10)]
    [InlineData(false, "first", 3)]
    public async Task TranscriptExitOnlyCountsCompleteFinalRowOnce(bool complete, string expectedModel, int expectedInput)
    {
        var directory = Directory.CreateTempSubdirectory("derminal-transcript-");
        try
        {
            using var store = new HostStore(":memory:");
            string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
            var sessions = new SessionManager(store, new HostLog(directory.FullName),
                (cmd, $"\"{cmd}\" /D /Q /C \"set /p reply= <CONIN$\""));
            var client = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
            var exited = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            sessions.Changed += item =>
            {
                if (!HookStatus.IsLive(item.Status))
                {
                    exited.TrySetResult();
                }
            };
            try
            {
                var (sid, error) = sessions.Create(client, directory.FullName, null, null, null);
                Assert.Null(error);
                var created = Assert.Single(sessions.List());
                Guid id = Assert.IsType<Guid>(created.ClaudeSessionId);
                Assert.Equal("claude", JsonSerializer.SerializeToElement(created, WireJson.Options).Text("activity"));
                string path = Path.Combine(directory.FullName, $"{id:D}.jsonl");
                const string first = """{"type":"assistant","message":{"model":"first","usage":{"input_tokens":3}}}""";
                const string last = """{"type":"assistant","message":{"model":"final","usage":{"input_tokens":7}}}""";
                File.WriteAllText(path, first + "\n" + last[..^1]);
                sessions.Hook(sid, "SessionStart", JsonSerializer.SerializeToElement(new { session_id = id, transcript_path = path }));
                sessions.RefreshTranscripts();
                Assert.Equal("first", Assert.Single(sessions.List()).Model);

                if (complete)
                {
                    File.AppendAllText(path, last[^1..]);
                }

                sessions.RefreshTranscripts();
                var live = Assert.Single(sessions.List());
                Assert.Equal("first", live.Model);
                Assert.Equal(new TokenUsage(3, 0, 0, 0), live.Usage);

                Assert.Null(await sessions.InputAsync(client, sid, Guid.NewGuid(), "done\r"u8.ToArray()).WaitAsync(TimeSpan.FromSeconds(10)));
                await exited.Task.WaitAsync(TimeSpan.FromSeconds(10));
            }
            finally
            {
                await sessions.StopAsync(); // Join the exit watcher, including its final transcript refresh.
            }

            var saved = Assert.Single(store.Sessions());
            Assert.Equal("completed", saved.Status);
            Assert.Equal(expectedModel, saved.Model);
            Assert.Equal(new TokenUsage(expectedInput, 0, 0, 0), saved.Usage);
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    private static ConPty StartWithRedirectedParent(string executable, string arguments, string cwd, ByteRing ring)
    {
        using var input = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
        using var output = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
        int[] streams = [-10, -11, -12];
        nint[] original = streams.Select(GetStdHandle).ToArray();
        try
        {
            for (int i = 0; i < streams.Length; i++)
            {
                var handle = i == 0 ? input.ClientSafePipeHandle : output.ClientSafePipeHandle;
                Native.Check(SetStdHandle(streams[i], handle.DangerousGetHandle()));
            }

            return ConPty.Start(executable, arguments, cwd, ClaudeCommand.EnvironmentBlock(Guid.NewGuid(), 0, []),
                120, 30, (bytes, length) => ring.Append(bytes.AsSpan(0, length)));
        }
        finally
        {
            for (int i = 0; i < streams.Length; i++)
            {
                Native.Check(SetStdHandle(streams[i], original[i]));
            }
        }
    }

    [LibraryImport("kernel32.dll")]
    private static partial nint GetStdHandle(int stream);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetStdHandle(int stream, nint handle);
}
