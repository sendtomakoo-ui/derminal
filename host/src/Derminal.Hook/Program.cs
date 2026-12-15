using System.Globalization;
using System.Net.Http.Headers;
using System.Text.Json;

await Task.Run(SendHookAsync).WaitAsync(TimeSpan.FromSeconds(2)).ContinueWith(static task => _ = task.Exception,
    CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);

static async Task SendHookAsync()
{
    if (!Guid.TryParseExact(Environment.GetEnvironmentVariable("DERMINAL_SID"), "D", out Guid sid) ||
        !int.TryParse(Environment.GetEnvironmentVariable("DERMINAL_HOOK_PORT"), NumberStyles.None,
            CultureInfo.InvariantCulture, out int port) || port is <= 0 or > 65535 ||
        Environment.GetEnvironmentVariable("DERMINAL_HOOK_TOKEN") is not { Length: 64 } token)
    {
        return;
    }

    using var timer = new CancellationTokenSource(TimeSpan.FromSeconds(2));
    var cancellation = timer.Token;
    using Stream stdin = Console.OpenStandardInput();
    using var input = new MemoryStream();
    byte[] buffer = new byte[8192];
    int read;
    while ((read = await stdin.ReadAsync(buffer, cancellation).ConfigureAwait(false)) != 0)
    {
        if (input.Length + read > 4 * 1024 * 1024)
        {
            return;
        }

        input.Write(buffer, 0, read);
    }

    using var document = JsonDocument.Parse(input.GetBuffer().AsMemory(0, (int)input.Length));
    var payload = document.RootElement;
    if (!payload.TryGetProperty("hook_event_name", out var name) || name.ValueKind != JsonValueKind.String)
    {
        return;
    }

    using var body = new MemoryStream();
    using (var writer = new Utf8JsonWriter(body))
    {
        writer.WriteStartObject();
        writer.WriteString("event", name.GetString());
        writer.WritePropertyName("payload");
        payload.WriteTo(writer);
        writer.WriteEndObject();
    }

    body.Position = 0;
    using var client = new HttpClient(new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false });
    using var request = new HttpRequestMessage(HttpMethod.Post, new Uri($"http://127.0.0.1:{port}/hook/{sid:D}"));
    request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
    request.Content = new StreamContent(body);
    request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
    using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellation).ConfigureAwait(false);
}
