using System.Diagnostics;
using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class ClaudeCommandTests
{
    [Theory]
    [InlineData("", "'piped text' | claude 'two words' 'more words'", "[piped text]")]
    [InlineData("function global:claude { 'profile function' }; ", "claude", "profile function")]
    [InlineData("Set-Alias claude Write-Output; ", "claude 'profile alias'", "profile alias")]
    public async Task PowerShellRunsStandInAndRespectsProfile(string profile, string relaunch, string expected)
    {
        var root = Directory.CreateTempSubdirectory("derminal-O'Brien CLI ");
        try
        {
            string shim = Path.Combine(root.FullName, "stand in.cmd");
            File.WriteAllText(shim, """
                @echo off
                echo([%~1][%~2][%~3][%~4]
                if not "%~3"=="two words" exit /b 37
                set /p line=
                echo([%line%]
                exit /b 37
                """);
            string settings = Path.Combine(root.FullName, "hook's settings.json");
            var id = Guid.NewGuid();
            var launch = ClaudeCommand.PowerShellArguments(shim, settings, id);
            string args = launch.CommandLine[(launch.Executable.Length + 3)..];
            Assert.Equal(2, args.Count(c => c == '"'));
            // Run the generated -Command with an isolated profile and no real CLI on PATH.
            args = args.Insert(args.IndexOf('"', StringComparison.Ordinal) + 1, profile);
            var start = new ProcessStartInfo(launch.Executable, $"-NoProfile {args[..^1]}; {relaunch}; exit $LASTEXITCODE\"")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                WorkingDirectory = root.FullName,
            };
            start.Environment["PATH"] = Environment.SystemDirectory;
            using var shell = Process.Start(start)!;
            shell.StandardInput.Close();
            try
            {
                var output = shell.StandardOutput.ReadToEndAsync();
                var error = shell.StandardError.ReadToEndAsync();
                await shell.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(20));
                Assert.Empty(await error);
                Assert.Equal(37, shell.ExitCode);
                string first = $"[--settings][{settings}][--resume][{id:D}]";
                string[] lines = (await output).Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries);
                Assert.Equal(profile.Length == 0 ? [first, $"[--settings][{settings}][two words][more words]", expected]
                    : new[] { first, expected }, lines);
            }
            finally
            {
                if (!shell.HasExited)
                {
                    shell.Kill(entireProcessTree: true);
                }
            }
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }

    [Fact]
    public async Task UnrelatedExecutableVersionDoesNotEnableModernHooks()
    {
        var root = Directory.CreateTempSubdirectory("derminal-version-");
        try
        {
            // A class library has version metadata but cannot answer a CLI probe.
            string wrapper = Path.Combine(root.FullName, "wrapper.exe");
            File.Copy(typeof(ClaudeCommandTests).Assembly.Location, wrapper);
            Assert.True(Version.TryParse(FileVersionInfo.GetVersionInfo(wrapper).FileVersion, out _));
            var cli = new ClaudeAuth(new HostLog(root.FullName), executable: wrapper);
            Assert.Null(await cli.VersionAsync(CancellationToken.None));
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }

    [Theory]
    [InlineData("unknown", false)]
    [InlineData("2.1.334", false)]
    [InlineData("2.1.335", true)]
    [InlineData("2.1.346", true)]
    public async Task CliVersionSelectsSupportedHooks(string version, bool modern)
    {
        var root = Directory.CreateTempSubdirectory("derminal-version-");
        try
        {
            string shim = Path.Combine(root.FullName, "version.cmd");
            File.WriteAllText(shim, $"@if not \"%~1\"==\"--version\" exit /b 1\r\n@echo {version} (Claude Code)\r\n");
            var cli = new ClaudeAuth(new HostLog(root.FullName), executable: shim);
            var detected = await cli.VersionAsync(CancellationToken.None);
            Assert.Equal(version == "unknown" ? null : version, detected?.ToString());
            string exe = Path.Combine(root.FullName, "hook tool.exe");
            using var settings = JsonDocument.Parse(ClaudeCommand.HookSettings(exe, detected));
            var hooks = settings.RootElement.Field("hooks");
            Assert.Equal(modern ? 11 : 7, hooks.EnumerateObject().Count());
            foreach (string name in new[] { "PermissionRequest", "Interrupt", "PostToolUseFailure", "StopFailure" })
            {
                Assert.Equal(modern, hooks.TryGetProperty(name, out _));
            }

            foreach (var entry in hooks.EnumerateObject())
            {
                var hook = entry.Value[0].Field("hooks")[0];
                Assert.Equal(entry.Name is not ("SessionEnd" or "Interrupt"), hook.Field("async").GetBoolean());
                if (modern)
                {
                    Assert.Equal(exe, hook.Text("command"));
                    Assert.Empty(hook.Field("args").EnumerateArray());
                }
                else
                {
                    Assert.Equal(JsonValueKind.Undefined, hook.Field("args").ValueKind);
                }
            }
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }
}
