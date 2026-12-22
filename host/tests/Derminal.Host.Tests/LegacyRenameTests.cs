using System.Text.Json;

namespace Derminal.Host.Tests;

public sealed class LegacyRenameTests
{
    [Theory]
    [InlineData("  Trim me  ", "Trim me")]
    [InlineData("Bad\u001b[2J", null)]
    public void UnscopedRenameUsesLocalNameValidation(string value, string? expected)
    {
        using var store = new HostStore(":memory:");
        var id = Guid.NewGuid();
        var sid = Guid.NewGuid();
        string cwd = Path.GetTempPath();
        store.Save(new SessionItem(sid, id, "Original", cwd, "", false, "managed", "completed", DateTimeOffset.UtcNow,
            DateTimeOffset.UtcNow, 0, null, null, null, 120, 30, 0));
        var sessions = new SessionManager(store, new HostLog(cwd), discovery: new ClaudeDiscovery(cwd));
        var client = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
        var error = sessions.SetMetadata(client, sid, "rename", JsonSerializer.SerializeToElement(value));
        Assert.Equal(expected is null ? "invalid_value" : null, error);
        Assert.Equal(expected ?? "Original", Assert.Single(sessions.List()).Title);
        if (expected is not null) Assert.Equal((expected, true), store.Names()[id]);
        else Assert.Empty(store.Names());
    }
}
