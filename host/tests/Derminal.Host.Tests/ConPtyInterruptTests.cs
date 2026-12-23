namespace Derminal.Host.Tests;

public sealed partial class ConPtyTests
{
    [Theory]
    [InlineData("Start-Sleep -Seconds 60")]
    [InlineData("ping.exe -n 60 127.0.0.1")]
    public async Task CtrlCStopsProgramsEvenIfTheLauncherIgnoresIt(string program)
    {
        var root = Directory.CreateTempSubdirectory("derminal-interrupt-");
        try
        {
            string shell = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
            string command = $"\"{shell}\" -NoProfile -NoExit -Command \"try {{ Set-Content ready 1; {program} }} finally {{ [IO.File]::WriteAllText('done','1') }}\"";
            var output = new ByteRing(4096);
            Native.Check(Native.SetConsoleCtrlHandler(0, true));
            await using var pty = ConPty.Start(shell, command, root.FullName, ClaudeCommand.EnvironmentBlock(), 120, 30,
                (bytes, count) => output.Append(bytes.AsSpan(0, count)));
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            // A new PID alone does not tell us that ping is running and ready for Ctrl+C.
            while (!File.Exists(Path.Combine(root.FullName, "ready")) ||
                (program.StartsWith("ping", StringComparison.Ordinal) && output.Read(0, 4096).Data.AsSpan().IndexOf("TTL="u8) < 0))
            {
                await Task.Delay(25, timeout.Token);
            }

            Assert.True((await pty.WriteAsync(Guid.NewGuid(), [3], static () => true)).Written);
            while (!File.Exists(Path.Combine(root.FullName, "done")))
            {
                await Task.Delay(25, timeout.Token);
            }

            Assert.True((await pty.WriteAsync(Guid.NewGuid(), "exit 17\r"u8.ToArray(), static () => true)).Written);
            Assert.Equal(17, await pty.Exited.WaitAsync(timeout.Token));
        }
        finally
        {
            Native.Check(Native.SetConsoleCtrlHandler(0, false));
            root.Delete(recursive: true);
        }
    }
}
