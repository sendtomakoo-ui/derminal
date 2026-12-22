using System.Net;
using System.Net.NetworkInformation;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.Extensions.Logging;

namespace Derminal.Host;

internal sealed class HostServer(HostProtocol protocol, SessionManager sessions, HostLog log, byte[] localToken,
    IPEndPoint? testRemoteEndpoint = null)
{
    // Only the integration test passes an endpoint here. Host settings cannot override the listener address.
    private readonly IPEndPoint? _testRemote = testRemoteEndpoint is null ? null :
        IPAddress.IsLoopback(testRemoteEndpoint.Address) ? new(testRemoteEndpoint.Address, testRemoteEndpoint.Port) :
        throw new ArgumentOutOfRangeException(nameof(testRemoteEndpoint), "The test listener must be loopback.");
    public const int RemotePort = 47821;
    private readonly Dictionary<IPAddress, int> _handshakes = [];

    public WebApplication Local() => Build(IPAddress.Loopback, 0, null);

    public async Task RemoteLoopAsync(X509Certificate2 certificate, CancellationToken cancellation)
    {
        WebApplication? server = null;
        IPAddress? bound = null;
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(15));
        try
        {
            do
            {
                IPAddress? found = null;
                try
                {
                    found = _testRemote?.Address ?? TailscaleAddress.Current();
                }
                catch (NetworkInformationException ex)
                {
                    log.Write("tailnet_probe_failed", ex);
                }

                if (!Equals(found, bound))
                {
                    protocol.UpdateAddress(null);
                    if (server is not null)
                    {
                        await StopAsync(server).ConfigureAwait(false);
                        server = null;
                    }

                    bound = null;
                    if (found is not null && !cancellation.IsCancellationRequested)
                    {
                        try
                        {
                            server = Build(found, _testRemote?.Port ?? RemotePort, certificate);
                            await server.StartAsync(cancellation).ConfigureAwait(false);
                            bound = found;
                            protocol.UpdateAddress(new(found, new Uri(server.Urls.Single()).Port));
                            log.Write("tailnet_bound");
                        }
                        catch (Exception ex) when (ex is IOException or InvalidOperationException or System.Net.Sockets.SocketException)
                        {
                            log.Write("tailnet_bind_failed", ex);
                            if (server is not null)
                            {
                                await server.DisposeAsync().ConfigureAwait(false);
                                server = null;
                            }
                        }
                    }
                }
            }
            while (await timer.WaitForNextTickAsync(cancellation).ConfigureAwait(false));
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            // Stop the tailnet listener when the host shuts down.
        }
        finally
        {
            protocol.UpdateAddress(null);
            if (server is not null)
            {
                await StopAsync(server).ConfigureAwait(false);
            }
        }
    }

    public static async Task StopAsync(WebApplication host)
    {
        using var timer = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        try
        {
            await host.StopAsync(timer.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (timer.IsCancellationRequested)
        {
            // Do not wait longer than three seconds for clients to disconnect.
        }
        finally
        {
            await host.DisposeAsync().ConfigureAwait(false);
        }
    }

    private WebApplication Build(IPAddress ip, int port, X509Certificate2? cert)
    {
        var builder = WebApplication.CreateEmptyBuilder(new WebApplicationOptions
        {
            Args = [],
            ContentRootPath = AppContext.BaseDirectory,
        });
        // Ignore ASPNETCORE_ variables and appsettings files so only this code can add a listener.
        builder.Configuration.Sources.Clear();
        builder.Logging.ClearProviders();
        builder.WebHost.UseKestrel(options =>
        {
            options.AddServerHeader = false;
            options.Limits.MaxRequestBodySize = (4 * 1024 * 1024) + (64 * 1024);
            options.Limits.MaxConcurrentConnections = 64;
            options.Limits.MaxConcurrentUpgradedConnections = 32;
            options.Limits.RequestHeadersTimeout = TimeSpan.FromSeconds(8);
            options.Listen(ip, port, listen =>
            {
                listen.Protocols = HttpProtocols.Http1;
                if (cert is not null)
                {
                    listen.UseHttps(cert);
                }
            });
        });
        var app = builder.Build();
        app.UseWebSockets(new WebSocketOptions { KeepAliveInterval = TimeSpan.FromSeconds(30) });
        app.Run(context => HandleAsync(context, cert is null));
        return app;
    }

    private async Task HandleAsync(HttpContext context, bool local)
    {
        string path = context.Request.Path.Value ?? string.Empty;
        if (path == "/v1" && context.WebSockets.IsWebSocketRequest && context.Connection.RemoteIpAddress is { } ip)
        {
            if (context.Request.Headers.ContainsKey("Origin"))
            {
                context.Response.StatusCode = StatusCodes.Status403Forbidden;
                return;
            }

            bool reserved = !local;
            if (reserved && (protocol.Blocked(ip) || !TryReserveHandshake(ip)))
            {
                context.Response.StatusCode = StatusCodes.Status429TooManyRequests;
                return;
            }

            try
            {
                var socket = await context.WebSockets.AcceptWebSocketAsync(new WebSocketAcceptContext
                {
                    DangerousEnableCompression = true,
                    DisableServerContextTakeover = true,
                }).ConfigureAwait(false);
                await protocol.ServeAsync(socket, ip, local, ReleaseHandshake, context.RequestAborted).ConfigureAwait(false);
            }
            finally
            {
                ReleaseHandshake();
            }

            return;

            // Release on authentication, or when the upgrade or handshake fails.
            void ReleaseHandshake()
            {
                if (!reserved)
                {
                    return;
                }

                reserved = false;
                lock (_handshakes)
                {
                    if (--_handshakes[ip] == 0)
                    {
                        _handshakes.Remove(ip);
                    }
                }
            }
        }

        if (local && path.StartsWith("/hook/", StringComparison.Ordinal) && HttpMethods.IsPost(context.Request.Method) &&
            Guid.TryParseExact(path.AsSpan(6), "D", out Guid sid) && sessions.HookAllowed(sid, Bearer(context)))
        {
            try
            {
                using var body = await JsonDocument.ParseAsync(context.Request.Body, cancellationToken: context.RequestAborted).ConfigureAwait(false);
                var payload = body.RootElement.Field("payload");
                if (body.RootElement.Text("event") is { Length: > 0 and <= 32 } @event && payload.Text("hook_event_name") == @event)
                {
                    sessions.Hook(sid, @event, payload);
                    context.Response.StatusCode = StatusCodes.Status204NoContent;
                    return;
                }
            }
            catch (JsonException)
            {
                // Reject invalid hook JSON without updating the session status.
            }

            context.Response.StatusCode = StatusCodes.Status400BadRequest;
            return;
        }

        if (local && ((path == "/status" && HttpMethods.IsGet(context.Request.Method)) ||
            (path == "/shutdown" && HttpMethods.IsPost(context.Request.Method))))
        {
            if (!HostAuth.VerifyToken(localToken, Bearer(context)))
            {
                context.Response.StatusCode = StatusCodes.Status401Unauthorized;
                return;
            }

            if (path == "/shutdown")
            {
                context.Response.OnCompleted(() =>
                {
                    protocol.RequestShutdown();
                    return Task.CompletedTask;
                });
                context.Response.StatusCode = StatusCodes.Status204NoContent;
                return;
            }

            await context.Response.WriteAsJsonAsync(new
            {
                version = Program.Version,
                running = true,
                sessions = sessions.List().Count(static item => HookStatus.IsLive(item.Status)),
            }, WireJson.Options, context.RequestAborted).ConfigureAwait(false);
            return;
        }

        context.Response.StatusCode = StatusCodes.Status404NotFound;
    }

    private bool TryReserveHandshake(IPAddress ip)
    {
        lock (_handshakes)
        {
            int count = _handshakes.GetValueOrDefault(ip);
            if (count >= 8)
            {
                return false;
            }

            _handshakes[ip] = count + 1;
            return true;
        }
    }

    private static string? Bearer(HttpContext context)
    {
        string value = context.Request.Headers.Authorization.ToString();
        return value.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase) ? value[7..] : null;
    }
}
