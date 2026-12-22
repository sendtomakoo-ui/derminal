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

            foreach (string name in new[] { "claude.exe", "claude.cmd" })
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

    public static (string Executable, string CommandLine) Arguments(string claude, Guid id, bool resume, string settings)
    {
        string args = $"{(resume ? "--resume" : "--session-id")} {id:D} --settings \"{settings}\"";
        if (!claude.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase))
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

    public static (string Executable, string CommandLine) PowerShellArguments(string? claude)
    {
        string shell = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
        string launch = "claude";
        if (claude is not null)
        {
            // PowerShell also treats smart quotes as single-quote delimiters.
            foreach (char quote in new[] { '\'', '‘', '’', '‚', '‛' })
            {
                claude = claude.Replace(quote.ToString(), new string(quote, 2), StringComparison.Ordinal);
            }

            launch = $"& '{claude}'";
        }

        return (shell, $"\"{shell}\" -NoLogo -NoExit -Command \"{launch}\"");
    }

    public static byte[] HookSettings(string hookExecutable)
    {
        string quoted = "'" + hookExecutable.Replace('\\', '/').Replace("'", "'\"'\"'", StringComparison.Ordinal) + "'";
        var hooks = new Dictionary<string, object>(StringComparer.Ordinal);
        foreach (string @event in new[] { "SessionStart", "UserPromptSubmit", "PreToolUse", "Notification", "Stop", "SessionEnd" })
        {
            hooks[@event] = new[] { new { hooks = new[] { new { type = "command", command = quoted, async = true, timeout = 2 } } } };
        }

        return JsonSerializer.SerializeToUtf8Bytes(new { hooks }, WireJson.Options);
    }

    public static unsafe string EnvironmentBlock(Guid sid = default, int hookPort = 0, byte[]? hookToken = null)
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

        // npm's claude.cmd can invoke node by name. Never prefer a project-local executable.
        env["NoDefaultCurrentDirectoryInExePath"] = "1";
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
