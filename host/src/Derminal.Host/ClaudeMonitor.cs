using System.ComponentModel;
using System.Diagnostics;
using System.Text.Json;

namespace Derminal.Host;

internal static class ClaudeMonitor
{
    public static async Task WatchAsync(ConPty pty, ClaudeDiscovery discovery, HostLog log, Action<string> changed)
    {
        string previous = "unknown";
        // The shell's exit task also stops polling on close and host shutdown.
        while (await Task.WhenAny(pty.Exited, Task.Delay(TimeSpan.FromSeconds(1))).ConfigureAwait(false) != pty.Exited)
        {
            string activity;
            try
            {
                activity = Detect(pty, discovery, log);
            }
            catch (Win32Exception ex)
            {
                log.Write("claude_job_query_failed", ex);
                activity = "unknown";
            }

            if (activity != previous && !pty.Exited.IsCompleted)
            {
                changed(activity);
                previous = activity;
            }
        }
    }

    private static string Detect(ConPty pty, ClaudeDiscovery discovery, HostLog log)
    {
        string fallback = "powershell";
        foreach (int pid in pty.JobProcessIds())
        {
            if (pid == pty.Pid)
            {
                continue;
            }

            try
            {
                using var process = Process.GetProcessById(pid);
                if (pty.Contains(process) && IsClaude(process.ProcessName, pid, process.StartTime.ToUniversalTime(), discovery) &&
                    !process.HasExited)
                {
                    return "claude";
                }
            }
            catch (Exception ex) when (ex is ArgumentException or InvalidOperationException)
            {
                // A short-lived child exited after the job snapshot.
                continue;
            }
            catch (Exception ex) when (ex is Win32Exception or IOException or UnauthorizedAccessException or JsonException)
            {
                log.Write("claude_process_query_failed", ex);
                fallback = "unknown";
            }
        }

        return fallback;
    }

    internal static bool IsClaude(string name, int pid, DateTimeOffset processStart, ClaudeDiscovery discovery) =>
        name.Equals("claude", StringComparison.OrdinalIgnoreCase) ||
        (name.Equals("node", StringComparison.OrdinalIgnoreCase) && discovery.ReadRegistration(pid, processStart) is not null);
}
