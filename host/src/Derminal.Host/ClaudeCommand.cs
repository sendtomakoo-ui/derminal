using System.Runtime.InteropServices;
using System.Text.Json;

namespace Derminal.Host;

internal static partial class ClaudeCommand
{
    public static string? Find()
    {
        string local = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin");
        foreach (string directory in (Environment.GetEnvironmentVariable("PATH") ?? string.Empty).Split(Path.PathSeparator).Append(local))
        {
            if (ApprovedDirectory.Normalize(directory.Trim().Trim('"')) is not { } path)
            {
                continue;
            }

            foreach (string name in new[] { "claude.exe", "claude.cmd", "claude.bat" })
            {
                string file = Path.Combine(path, name);
                if (File.Exists(file))
                {
                    return file;
                }
            }
        }

        return null;
    }

    public static bool IsScript(string? cli) => cli is not null &&
        (cli.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) || cli.EndsWith(".bat", StringComparison.OrdinalIgnoreCase));

    public static (string Executable, string CommandLine) Arguments(string claude, Guid id, bool resume, string settings)
    {
        string args = $"{(resume ? "--resume" : "--session-id")} {id:D} --settings \"{settings}\"";
        if (!IsScript(claude))
        {
            return (claude, $"\"{claude}\" {args}");
        }

        // cmd.exe expands variables between percent signs even inside quotes.
        if (claude.Contains('%', StringComparison.Ordinal) || settings.Contains('%', StringComparison.Ordinal))
        {
            throw new InvalidOperationException("A Claude command script cannot use a path containing percent expansion.");
        }

        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        return (cmd, $"\"{cmd}\" /d /s /v:off /c \"\"{claude}\" {args}\"");
    }

    public static (string Executable, string CommandLine) PowerShellArguments(string? claude, string? settings = null, Guid? resume = null)
    {
        string shell = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
        string args = resume is Guid id ? $" --resume {id:D}" : string.Empty;
        string launch = "claude" + args;
        if (claude is not null)
        {
            string run = "& " + Literal(claude) + (settings is null ? string.Empty : " --settings " + Literal(settings));
            // Leave profile customizations intact. In that case only our first launch gets hooks.
            launch = $"if ((Test-Path Function:claude) -or (Test-Path Alias:claude)) {{ {run}{args} }} else {{ " +
                $"function global:claude {{ if ($MyInvocation.ExpectingInput) {{ $input | {run} @args }} else {{ {run} @args }}; " +
                $"$global:LASTEXITCODE = $LASTEXITCODE }}; claude{args} }}";
        }

        return (shell, $"\"{shell}\" -NoLogo -NoExit -Command \"{launch}\"");
    }

    private static string Literal(string path)
    {
        // PowerShell also treats smart quotes as single-quote delimiters.
        foreach (char quote in new[] { '\'', '‘', '’', '‚', '‛' })
        {
            path = path.Replace(quote.ToString(), new string(quote, 2), StringComparison.Ordinal);
        }

        return $"'{path}'";
    }

    public static byte[] HookSettings(string hookExecutable, Version? version = null)
    {
        bool modern = version >= new Version(2, 1, 335);
        string command = modern ? hookExecutable : "'" + hookExecutable.Replace('\\', '/').Replace("'", "'\"'\"'", StringComparison.Ordinal) + "'";
        string[]? args = modern ? [] : null;
        string[] events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "SessionEnd"];
        if (modern)
        {
            events = [.. events, "PostToolUseFailure", "PermissionRequest", "StopFailure", "Interrupt"];
        }

        var hooks = new Dictionary<string, object>(StringComparer.Ordinal);
        foreach (string name in events)
        {
            var hook = new { type = "command", command, args, async = name is not ("Interrupt" or "SessionEnd"), timeout = 2 };
            hooks[name] = new[] { new { hooks = new[] { hook } } };
        }

        return JsonSerializer.SerializeToUtf8Bytes(new { hooks }, WireJson.Options);
    }

    public static unsafe string EnvironmentBlock(Guid sid = default, int hookPort = 0, byte[]? hookToken = null, string? claude = null)
    {
        var env = new SortedDictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        char* block = GetEnvironmentStrings();
        if (block is null)
        {
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastPInvokeError());
        }

        try
        {
            for (char* cursor = block; *cursor != '\0';)
            {
                string entry = new(cursor);
                int separator = entry.IndexOf('=', 1);
                if (separator > 0)
                {
                    env[entry[..separator]] = entry[(separator + 1)..];
                }

                cursor += entry.Length + 1;
            }
        }
        finally
        {
            FreeEnvironmentStrings(block);
        }

        // npm shims can invoke node by name. Leave native launches' inherited policy alone.
        if (IsScript(claude))
        {
            env["NoDefaultCurrentDirectoryInExePath"] = "1";
        }

        if (hookToken is null)
        {
            env.Remove("DERMINAL_SID");
            env.Remove("DERMINAL_HOOK_PORT");
            env.Remove("DERMINAL_HOOK_TOKEN");
        }
        else
        {
            env["DERMINAL_SID"] = sid.ToString("D");
            env["DERMINAL_HOOK_PORT"] = hookPort.ToString(System.Globalization.CultureInfo.InvariantCulture);
            env["DERMINAL_HOOK_TOKEN"] = System.Text.Encoding.ASCII.GetString(hookToken);
        }

        return string.Join('\0', env.Select(static item => $"{item.Key}={item.Value}")) + "\0\0";
    }

    [LibraryImport("kernel32.dll", EntryPoint = "GetEnvironmentStringsW", SetLastError = true)]
    private static unsafe partial char* GetEnvironmentStrings();

    [LibraryImport("kernel32.dll", EntryPoint = "FreeEnvironmentStringsW")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static unsafe partial bool FreeEnvironmentStrings(char* block);
}
