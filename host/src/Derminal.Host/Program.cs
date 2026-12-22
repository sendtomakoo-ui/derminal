using System.Diagnostics;
using System.Net.Http.Headers;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Derminal.Host;

internal static class Program
{
    private const string InstanceName = @"Local\DERMINAL-Host";

    public static string Version => Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "1.0.0";

    private static async Task<int> Main(string[] args)
    {
        if (args.Length != 0)
        {
            ParentConsole.AttachIfNeeded();
            return args is ["--version"] ? ShowVersion() : args is ["--status"] ? await QueryAsync(shutdown: false).ConfigureAwait(false)
                : args is ["--shutdown"] ? await QueryAsync(shutdown: true).ConfigureAwait(false) : Usage();
        }

        using var instance = new Mutex(false, InstanceName, out bool created);
        if (!created)
        {
            return 0;
        }

        var log = new HostLog();
        try
        {
            await RunAsync(log).ConfigureAwait(false);
            return 0;
        }
        catch (Exception ex)
        {
            log.Write("host_failed", ex);
            return 1;
        }
    }

    private static async Task RunAsync(HostLog log)
    {
        HostFiles.Initialize();
        using var store = new HostStore(HostFiles.DatabaseFile);
        using var certificate = HostFiles.LoadCertificate();
        byte[] token = HostAuth.NewToken();
        using var stop = new CancellationTokenSource();
        var sessions = new SessionManager(store, log);
        string fingerprint = certificate.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant();
        var protocol = new HostProtocol(store, sessions, log, token, fingerprint, stop.Cancel);
        var server = new HostServer(protocol, sessions, log, token);
        var local = server.Local();
        Task remote = Task.CompletedTask;
        Task maintenance = Task.CompletedTask;
        Task account = Task.CompletedTask;
        try
        {
            await local.StartAsync(stop.Token).ConfigureAwait(false);
            string address = local.Urls.Single();
            int localPort = new Uri(address).Port;
            var cli = new ClaudeAuth(log);
            await sessions.StartHooksAsync(localPort, cli, stop.Token).ConfigureAwait(false);
            HostFiles.WriteEndpoint(localPort, token);
            log.Write("host_started");
            remote = server.RemoteLoopAsync(certificate, stop.Token);
            maintenance = RefreshLoopAsync(sessions, log, stop.Token);
            account = cli.RunAsync(sessions, protocol.HasAuthenticatedClients, protocol.UpdateAccount, stop.Token);
            await Task.Delay(Timeout.InfiniteTimeSpan, stop.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (stop.IsCancellationRequested)
        {
            // An authenticated client requested shutdown.
        }
        finally
        {
            await stop.CancelAsync().ConfigureAwait(false);
            HostFiles.TryDelete(HostFiles.EndpointFile);
            protocol.CloseAll();
            await Task.WhenAll(HostServer.StopAsync(local), remote, maintenance, account, sessions.StopAsync()).ConfigureAwait(false);
            CryptographicOperations.ZeroMemory(token);
            log.Write("host_stopped");
        }
    }

    private static async Task RefreshLoopAsync(SessionManager sessions, HostLog log, CancellationToken cancellation)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
        try
        {
            while (await timer.WaitForNextTickAsync(cancellation).ConfigureAwait(false))
            {
                try
                {
                    sessions.RefreshTranscripts();
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or Microsoft.Data.Sqlite.SqliteException)
                {
                    log.Write("transcript_refresh_failed", ex);
                }
            }
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            // The host cancels the wait for the next tick on shutdown.
        }
    }

    private static async Task<int> QueryAsync(bool shutdown)
    {
        byte[]? token = null;
        try
        {
            if (shutdown && !HasInstance())
            {
                return AlreadyStopped();
            }

            var endpoint = HostFiles.ReadEndpoint();
            token = endpoint.Token;
            using var client = new HttpClient(new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false })
            {
                Timeout = TimeSpan.FromSeconds(2),
            };
            using var request = new HttpRequestMessage(shutdown ? HttpMethod.Post : HttpMethod.Get,
                new Uri($"http://127.0.0.1:{endpoint.Port}/{(shutdown ? "shutdown" : "status")}"));
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Encoding.UTF8.GetString(token));
            using var response = await client.SendAsync(request).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
            {
                Console.Error.WriteLine("The DERMINAL host rejected the request.");
                return 1;
            }

            if (shutdown)
            {
                // Wait for the host to exit before the uninstaller removes the runtime.
                var elapsed = Stopwatch.StartNew();
                while (HasInstance())
                {
                    if (elapsed.Elapsed >= TimeSpan.FromSeconds(15))
                    {
                        Console.Error.WriteLine("DERMINAL host did not stop within 15 seconds.");
                        return 1;
                    }

                    await Task.Delay(50).ConfigureAwait(false);
                }

                Console.WriteLine("DERMINAL host stopped.");
            }
            else
            {
                Console.WriteLine(await response.Content.ReadAsStringAsync().ConfigureAwait(false));
            }

            return 0;
        }
        catch (Exception ex) when (ex is IOException or HttpRequestException or OperationCanceledException or UnauthorizedAccessException or
            CryptographicException or JsonException or InvalidDataException)
        {
            if (shutdown && !HasInstance())
            {
                return AlreadyStopped();
            }

            Console.WriteLine("DERMINAL host is not reachable.");
            return 1;
        }
        finally
        {
            if (token is not null)
            {
                CryptographicOperations.ZeroMemory(token);
            }
        }
    }

    private static bool HasInstance()
    {
        if (!Mutex.TryOpenExisting(InstanceName, out var instance))
        {
            return false;
        }

        instance.Dispose();
        return true;
    }

    private static int AlreadyStopped()
    {
        Console.WriteLine("DERMINAL host is not running.");
        return 0;
    }

    private static int ShowVersion()
    {
        Console.WriteLine(Version);
        return 0;
    }

    private static int Usage()
    {
        Console.Error.WriteLine("Usage: Derminal.Host [--version | --status | --shutdown]");
        return 2;
    }
}
