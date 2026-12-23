using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Derminal.Host;

internal sealed record ClaudeAccount(string State, [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Method)
{
    public static ClaudeAccount Unknown { get; } = new("unknown", null);
}

internal sealed partial class ClaudeAuth(HostLog log, TimeProvider? clock = null, string? executable = null, Func<bool>? keyPresent = null)
{
    private readonly TimeProvider _clock = clock ?? TimeProvider.System;

    public async Task RunAsync(SessionManager sessions, Func<bool> connected, Action<ClaudeAccount> report, CancellationToken cancellation)
    {
        // All three callbacks run under the session lock. Only the refresh flag crosses threads.
        var running = new HashSet<Guid>();
        int refresh = 0;
        void Observe(SessionItem item)
        {
            if (item.Kind != "powershell")
            {
                return;
            }

            if (item.Activity == "claude")
            {
                running.Add(item.Sid);
            }
            else if (running.Remove(item.Sid) && item.Activity == "powershell")
            {
                Interlocked.Exchange(ref refresh, 1);
            }
        }

        using var subscription = sessions.Subscribe(items => Array.ForEach(items, Observe), Observe, sid => running.Remove(sid));
        try
        {
            await Task.Yield();
            string? cli = null;
            string? command = null;
            using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
            var due = DateTimeOffset.MinValue;
            do
            {
                if (!connected())
                {
                    due = DateTimeOffset.MinValue;
                    continue;
                }

                if (Interlocked.Exchange(ref refresh, 0) == 0 && _clock.GetUtcNow() < due)
                {
                    continue;
                }

                if (cli is null && (cli = executable ?? ClaudeCommand.Find()) is not null)
                {
                    log.Write($"claude_resolved {cli}");
                }

                if (cli is not null)
                {
                    command ??= await CommandAsync(cli, "auth status --help", StatusCommand, cancellation).ConfigureAwait(false);
                }

                var account = cli is null || command is null ? null : await CommandAsync(cli, command, ParseStatus, cancellation).ConfigureAwait(false);
                account ??= (keyPresent?.Invoke() ?? HasApiKey()) ? new("loggedIn", "apiKey") : ClaudeAccount.Unknown;
                due = _clock.GetUtcNow().AddSeconds(10);
                report(account);
            }
            while (await timer.WaitForNextTickAsync(cancellation).ConfigureAwait(false));
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            // Host shutdown cancels both an active check and the refresh timer.
        }
    }

    public async Task<Version?> VersionAsync(CancellationToken cancellation)
    {
        string? cli = executable ?? ClaudeCommand.Find();
        if (cli is null)
        {
            return null;
        }

        if (cli.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                var info = FileVersionInfo.GetVersionInfo(cli);
                if (info.ProductName == "Claude Code" && Version.TryParse(info.FileVersion, out var version))
                {
                    return version;
                }
            }
            catch (Exception ex) when (ex is Win32Exception or IOException or UnauthorizedAccessException)
            {
                // The CLI may be changing during an update. Try the bounded probe below.
            }
        }

        return await CommandAsync(cli, "--version", static (code, output) =>
        {
            string text = System.Text.Encoding.UTF8.GetString(output.Span).Trim();
            return code == 0 && Version.TryParse(text.Split(' ', 2)[0], out var version) ? version : null;
        }, cancellation, timeoutSeconds: 2).ConfigureAwait(false);
    }

    private static string? StatusCommand(int code, ReadOnlyMemory<byte> output)
    {
        if (code != 0 || output.Span.IndexOf("auth status"u8) < 0)
        {
            return null;
        }

        return output.Span.IndexOf("--json"u8) >= 0 ? "auth status --json" : "auth status";
    }

    private static ClaudeAccount? ParseStatus(int code, ReadOnlyMemory<byte> output)
    {
        // Some CLI versions return exit code 1 along with an explicit logged-out result.
        if (code is not (0 or 1))
        {
            return null;
        }

        if (output.Span.StartsWith("Not logged in"u8) || output.Span.StartsWith("Logged out"u8))
        {
            return new("loggedOut", null);
        }

        if (code == 0 && output.Span.StartsWith("Logged in"u8))
        {
            return new("loggedIn", output.Span.IndexOf("API key"u8) >= 0 ? "apiKey" : "account");
        }

        using var document = JsonDocument.Parse(output);
        if (!document.RootElement.Boolean("loggedIn", out bool loggedIn))
        {
            return null;
        }

        if (!loggedIn)
        {
            return new("loggedOut", null);
        }

        string? method = document.RootElement.Text("authMethod") switch
        {
            "api_key" or "apiKey" or "api-key" => "apiKey",
            "claude.ai" or "account" or "oauth" => "account",
            _ => null,
        };
        return code == 0 ? new("loggedIn", method) : null;
    }

    private async Task<T?> CommandAsync<T>(string cli, string arguments, Func<int, ReadOnlyMemory<byte>, T?> parse,
        CancellationToken cancellation, int timeoutSeconds = 5) where T : class
    {
        bool script = ClaudeCommand.IsScript(cli);
        if (script && cli.Contains('%', StringComparison.Ordinal))
        {
            log.Write("claude_auth_invalid_path");
            return null;
        }

        using var process = new Process
        {
            StartInfo = new ProcessStartInfo
            {
                FileName = script ? Path.Combine(Environment.SystemDirectory, "cmd.exe") : cli,
                Arguments = script ? $"/d /s /v:off /c \"\"{cli}\" {arguments}\"" : arguments,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            },
        };
        if (script)
        {
            process.StartInfo.Environment["NoDefaultCurrentDirectoryInExePath"] = "1";
        }

        cancellation.ThrowIfCancellationRequested();
        byte[] buffer = new byte[64 * 1024 + 1];
        try
        {
            process.Start();
            using var stdout = process.StandardOutput;
            using var stderr = process.StandardError;
            try
            {
                process.StandardInput.Close();
                var read = stdout.BaseStream.ReadAtLeastAsync(buffer, buffer.Length, throwOnEndOfStream: false, cancellation).AsTask();
                var drain = stderr.BaseStream.CopyToAsync(Stream.Null, cancellation);
                await Task.WhenAll(read, drain, process.WaitForExitAsync(cancellation))
                    .WaitAsync(TimeSpan.FromSeconds(timeoutSeconds), cancellation).ConfigureAwait(false);
                int size = await read.ConfigureAwait(false);
                if (size == buffer.Length)
                {
                    log.Write("claude_auth_output_too_large");
                    return null;
                }

                return parse(process.ExitCode, buffer.AsMemory(0, size));
            }
            finally
            {
                if (!process.HasExited)
                {
                    process.Kill(entireProcessTree: true);
                }
            }
        }
        catch (TimeoutException)
        {
            log.Write("claude_auth_timeout");
            return null;
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException or JsonException or UnauthorizedAccessException or AggregateException)
        {
            // Do not log command output, paths or parser diagnostics.
            log.Write("claude_auth_failed");
            return null;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(buffer);
        }
    }

    // A zero-length buffer asks Windows for the required size including the terminator, never the value.
    private static bool HasApiKey() => GetEnvironmentVariable("ANTHROPIC_API_KEY", IntPtr.Zero, 0) > 1;

    [LibraryImport("kernel32.dll", EntryPoint = "GetEnvironmentVariableW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial uint GetEnvironmentVariable(string name, IntPtr buffer, uint size);
}
