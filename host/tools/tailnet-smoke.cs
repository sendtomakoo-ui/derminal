#:property PublishAot=false

using System.Net;
using System.Net.WebSockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

// smoke.ps1 -ProbeTailnet uses standard input to keep the local token off the command line.
string token = Console.ReadLine() ?? throw new InvalidOperationException("Pass the local token on standard input.");
using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(25));
var cancellation = timeout.Token;
using var desktop = new ClientWebSocket();
desktop.Options.Proxy = new WebProxy();
await desktop.ConnectAsync(new Uri($"ws://127.0.0.1:{int.Parse(args[0], System.Globalization.CultureInfo.InvariantCulture)}/v1"), cancellation);
await Send(desktop, new { t = "local_auth", token });
await Receive(desktop, "auth_ok");
await Send(desktop, new { t = "pair_offer" });
var offer = await Receive(desktop, "pair_offer");
var uri = new Uri(offer.GetProperty("uri").GetString()!);
var fields = uri.Query[1..].Split('&').Select(static pair => pair.Split('=', 2))
    .ToDictionary(static pair => pair[0], static pair => Uri.UnescapeDataString(pair[1]), StringComparer.Ordinal);
byte[] address = IPAddress.Parse(fields["h"]).GetAddressBytes();
Require(address.Length == 4 && address[0] == 100 && (address[1] & 0xC0) == 64 && fields["p"] == "47821", "Wrong pairing listener.");
byte[] fingerprint = Convert.FromHexString(fields["fp"]);
var remoteUri = new Uri($"wss://{fields["h"]}:{fields["p"]}/v1");
string? deviceId = null;
byte[] secret = RandomNumberGenerator.GetBytes(32);
try
{
    string pairingNonce;
    using (var phone = Phone())
    {
        await phone.ConnectAsync(remoteUri, cancellation);
        pairingNonce = (await Receive(phone, "hello")).GetProperty("nonce").GetString()!;
        await Send(phone, new { t = "pair_request", code = fields["c"], deviceName = "DERMINAL smoke", platform = "test", secret = Convert.ToBase64String(secret) });
        var request = await Receive(desktop, "pair_pending");
        await Send(desktop, new { t = "pair_decide", requestId = request.GetProperty("requestId"), approve = true, readOnly = true });
        var result = await Receive(phone, "pair_result");
        Require(result.GetProperty("ok").GetBoolean() && result.GetProperty("readOnly").GetBoolean(), "Pairing approval did not reach the peer.");
        deviceId = result.GetProperty("deviceId").GetString()!;
    }

    using (var replay = Phone())
    {
        await replay.ConnectAsync(remoteUri, cancellation);
        await Receive(replay, "hello");
        await Send(replay, new { t = "pair_request", code = fields["c"], deviceName = "DERMINAL smoke", platform = "test", secret = Convert.ToBase64String(secret) });
        Require(!(await Receive(replay, "pair_result")).GetProperty("ok").GetBoolean(), "Consumed code was accepted again.");
    }

    using var paired = Phone();
    await paired.ConnectAsync(remoteUri, cancellation);
    string nonce = (await Receive(paired, "hello")).GetProperty("nonce").GetString()!;
    Require(nonce != pairingNonce, "Authentication nonce was reused.");
    string mac = Convert.ToBase64String(HMACSHA256.HashData(secret, Encoding.UTF8.GetBytes($"derminal-auth-v1|{deviceId}|{nonce}")));
    await Send(paired, new { t = "auth", deviceId, mac });
    Require((await Receive(paired, "auth_ok")).GetProperty("readOnly").GetBoolean(), "Device's read-only flag was lost across authentication.");
    await Send(paired, new { t = "settings_get" });
    Require((await Receive(paired, "error")).GetProperty("reason").GetString() == "local_only", "Remote settings were accessible.");
    await Send(desktop, new { t = "revoke", deviceId });
    await Receive(paired, "revoked");
    var remaining = await Receive(desktop, "devices", frame => !frame.GetProperty("items").EnumerateArray()
        .Any(item => item.GetProperty("deviceId").GetString() == deviceId));
    Require(remaining.GetProperty("items").ValueKind == JsonValueKind.Array, "Device list is invalid.");
    deviceId = null;
    Console.WriteLine("Tailnet WSS checks passed: pinned TLS, single-use pairing codes, HMAC authentication with a fresh nonce, the read-only device flag, local-only settings, and device revocation.");
}
finally
{
    CryptographicOperations.ZeroMemory(secret);
    if (deviceId is not null && desktop.State == WebSocketState.Open && !cancellation.IsCancellationRequested)
    {
        await Send(desktop, new { t = "revoke", deviceId });
    }
}

ClientWebSocket Phone()
{
    var socket = new ClientWebSocket();
    socket.Options.Proxy = new WebProxy();
    socket.Options.RemoteCertificateValidationCallback = (_, certificate, _, _) => certificate is not null &&
        CryptographicOperations.FixedTimeEquals(fingerprint, SHA256.HashData(certificate.GetRawCertData()));
    return socket;
}

async Task Send(ClientWebSocket socket, object message) => await socket.SendAsync(
    JsonSerializer.SerializeToUtf8Bytes(message).AsMemory(), WebSocketMessageType.Text, true, cancellation);

async Task<JsonElement> Receive(ClientWebSocket socket, string expected, Func<JsonElement, bool>? matches = null)
{
    byte[] buffer = new byte[8192];
    while (true)
    {
        using var message = new MemoryStream();
        ValueWebSocketReceiveResult result;
        do
        {
            result = await socket.ReceiveAsync(buffer.AsMemory(), cancellation);
            Require(result.MessageType == WebSocketMessageType.Text, "Socket closed before the expected response.");
            message.Write(buffer, 0, result.Count);
        }
        while (!result.EndOfMessage);

        using var json = JsonDocument.Parse(message.GetBuffer().AsMemory(0, (int)message.Length));
        string? type = json.RootElement.GetProperty("t").GetString();
        if (type == expected && (matches is null || matches(json.RootElement)))
        {
            return json.RootElement.Clone();
        }

        Require(type is not ("error" or "auth_fail"), "Host rejected the tailnet smoke request.");
    }
}

static void Require(bool condition, string error)
{
    if (!condition)
    {
        throw new InvalidOperationException(error);
    }
}
