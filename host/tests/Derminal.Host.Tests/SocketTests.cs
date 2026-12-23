using System.Net;
using System.Net.WebSockets;
using System.Security.Cryptography;

namespace Derminal.Host.Tests;

public sealed partial class WssIntegrationTests
{
    [Fact]
    public async Task SocketLoopbackLoginNeverBansDesktop()
    {
        await using var host = await TestHost.StartAsync();
        for (int i = 0; i < 5; i++)
        {
            using var local = TestPeer.Create(host.Cancellation);
            await local.ConnectAsync(host.LocalUri);
            await local.SendAsync(new { t = "local_auth", token = "invalid" });
            await local.ExpectAsync("auth_fail");
        }

        using var desktop = await host.DesktopAsync();
        Assert.Equal("local", desktop.Auth.Text("deviceId"));
    }

    [Fact]
    public async Task SocketUpgradeWithOriginIsForbidden()
    {
        await using var host = await TestHost.StartAsync();
        using var browser = new ClientWebSocket();
        browser.Options.Proxy = new WebProxy();
        browser.Options.CollectHttpResponseDetails = true;
        browser.Options.SetRequestHeader("Origin", "null");
        await Assert.ThrowsAsync<WebSocketException>(() => browser.ConnectAsync(host.LocalUri, host.Cancellation));
        Assert.Equal(HttpStatusCode.Forbidden, browser.HttpStatusCode);
    }

    [Fact]
    public async Task SocketLimitAppliesOnlyToUnauthenticatedRemotePeers()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var offer = await host.OfferAsync(desktop);
        var paired = await host.PairAsync(desktop, offer, readOnly: false);
        using var active = await host.AuthenticateAsync(paired);
        var pending = new List<TestPeer>();
        try
        {
            for (int i = 0; i < 8; i++)
            {
                pending.Add(await host.OpenPhoneAsync(offer));
            }

            using var ninth = TestPeer.Create(host.Cancellation, offer.Fingerprint);
            await Assert.ThrowsAsync<WebSocketException>(() => ninth.ConnectAsync(offer.Uri));
            Assert.Equal(HttpStatusCode.TooManyRequests, ninth.StatusCode);

            var challenge = await pending[0].NextAsync("hello");
            string mac = Mac(paired.Secret, paired.DeviceId, challenge.Text("nonce")!);
            await pending[0].SendAsync(new { t = "auth", paired.DeviceId, mac });
            await pending[0].NextAsync("auth_ok");
            using var replacement = await host.OpenPhoneAsync(offer);
            await replacement.NextAsync("hello");

            for (int i = 0; i < 9; i++)
            {
                var local = TestPeer.Create(host.Cancellation);
                pending.Add(local);
                await local.ConnectAsync(host.LocalUri);
            }
        }
        finally
        {
            foreach (var peer in pending)
            {
                peer.Dispose();
            }
        }
    }

    [Fact]
    public async Task SocketPairPendingShowsObservedAddressNotClaimedAddress()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var offer = await host.OfferAsync(desktop);
        using var phone = await host.OpenPhoneAsync(offer);
        await phone.NextAsync("hello");
        await phone.SendAsync(new
        {
            t = "pair_request", offer.Code, deviceName = "fixture", platform = "test", ip = "100.64.1.1",
            secret = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)),
        });
        var pending = await desktop.ExpectAsync("pair_pending");
        Assert.Equal(IPAddress.Loopback.ToString(), pending.Text("ip"));
    }

    [Fact]
    public async Task SocketValidPairCodeWithBadDetailsDoesNotBanPhone()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        for (int i = 0; i < 5; i++)
        {
            var offer = await host.OfferAsync(desktop);
            using var phone = await host.OpenPhoneAsync(offer);
            await phone.NextAsync("hello");
            await phone.SendAsync(new { t = "pair_request", offer.Code, deviceName = "" });
            Assert.False((await phone.NextAsync("pair_result")).Field("ok").GetBoolean());
        }

        using var retry = await host.OpenPhoneAsync(await host.OfferAsync(desktop));
        await retry.NextAsync("hello");
    }

    [Fact]
    public async Task SocketPairRequestIsAuditedOnlyWithACode()
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var offer = await host.OfferAsync(desktop);
        foreach (object request in new object[] { new { t = "pair_request" }, new { t = "pair_request", code = "wrong" } })
        {
            using var phone = await host.OpenPhoneAsync(offer);
            await phone.NextAsync("hello");
            await phone.SendAsync(request);
            Assert.False((await phone.NextAsync("pair_result")).Field("ok").GetBoolean());
        }

        await desktop.SendAsync(new { t = "audit" });
        var audit = await desktop.ExpectAsync("audit");
        Assert.Single(audit.Field("items").EnumerateArray(), static item => item.Text("event") == "pair_denied");
    }

    [Theory]
    [InlineData(null)]
    [InlineData("{")]
    [InlineData("{}")]
    public async Task SocketHandshakeWithoutCredentialsDoesNotBanPhone(string? message)
    {
        await using var host = await TestHost.StartAsync();
        using var desktop = await host.DesktopAsync();
        var offer = await host.OfferAsync(desktop);
        // Run the real ten-second handshake deadlines concurrently, within the ban window.
        await Task.WhenAll(Enumerable.Range(0, 5).Select(async _ =>
        {
            using var waiting = await host.OpenPhoneAsync(offer);
            await waiting.NextAsync("hello");
            if (message is not null)
            {
                await waiting.SendTextAsync(message);
                await waiting.ExpectAsync("auth_fail");
            }
            else
            {
                await waiting.ExpectClosedAsync();
            }
        }));
        using var retry = TestPeer.Create(host.Cancellation, offer.Fingerprint);
        await retry.ConnectAsync(offer.Uri);
        await retry.NextAsync("hello");
    }
}
