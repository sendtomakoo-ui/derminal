using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Derminal.Host.Tests;

public sealed class LegacyNameTests : IDisposable
{
    private readonly DirectoryInfo _root = Directory.CreateTempSubdirectory("derminal-legacy-names-");
    private readonly Guid _id = Guid.NewGuid();
    private string Database => Path.Combine(_root.FullName, "host.db");

    public void Dispose() => _root.Delete(recursive: true);

    private void SeedLegacyCards(string? title)
    {
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Database, Pooling = false }.ToString());
        db.Open();
        using var command = db.CreateCommand();
        command.CommandText = "CREATE TABLE sessions (sid TEXT PRIMARY KEY, claude_session_id TEXT, metadata TEXT NOT NULL)";
        command.ExecuteNonQuery();
        var now = DateTimeOffset.UtcNow;
        var latest = new SessionItem(Guid.NewGuid(), _id, title ?? _root.Name, _root.FullName, "", false, "managed", "completed",
            now, now, 0, null, null, null, 120, 30, 0);
        var cards = new[]
        {
            latest,
            latest with { Sid = Guid.NewGuid(), Title = "Older", LastActivityAt = now.AddMinutes(-1) },
            latest with { Sid = Guid.NewGuid(), ClaudeSessionId = null, Title = "No conversation" },
            latest with { Sid = Guid.NewGuid(), ClaudeSessionId = Guid.NewGuid(), Title = @"C:\", Cwd = @"C:\" },
            latest with { Sid = Guid.NewGuid(), ClaudeSessionId = Guid.NewGuid(), Kind = "powershell",
                Title = Path.GetFileName(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) },
        };
        command.CommandText = "INSERT INTO sessions VALUES($sid, $id, $metadata)";
        foreach (var card in cards)
        {
            command.Parameters.Clear();
            command.Parameters.AddWithValue("$sid", card.Sid);
            command.Parameters.AddWithValue("$id", (object?)card.ClaudeSessionId ?? DBNull.Value);
            command.Parameters.AddWithValue("$metadata", JsonSerializer.Serialize(card, WireJson.Options));
            command.ExecuteNonQuery();
        }
    }

    [Theory]
    [InlineData(null, "Named in Claude")]
    [InlineData("Chosen", "Chosen")]
    public async Task ResumePrefersAChosenNameOverTheFolderName(string? title, string expected)
    {
        SeedLegacyCards(title);
        string cwd = _root.FullName;
        File.WriteAllText(Path.Combine(_root.CreateSubdirectory("projects/test").FullName, $"{_id:D}.jsonl"),
            JsonSerializer.Serialize(new { type = "user", cwd, message = new { content = "prompt" } }) + "\n" +
            """{"type":"custom-title","customTitle":"Named in Claude"}""" + "\n");
        using var store = new HostStore(Database);
        string cmd = Path.Combine(Environment.SystemDirectory, "cmd.exe");
        var sessions = new SessionManager(store, new HostLog(cwd), (cmd, $"\"{cmd}\" /d /q /k"), new ClaudeDiscovery(cwd));
        try
        {
            Assert.Equal(expected, Assert.Single(sessions.Discover().Resumable).Title);
            var client = new ClientIdentity(Guid.NewGuid(), "local", true, false, "127.0.0.1");
            var (sid, error) = sessions.Create(client, cwd, _id, null, null);
            Assert.Null(error);
            Assert.Equal(expected, sessions.List().Single(item => item.Sid == sid).Title);
            Assert.Equal(title is null ? 0 : 1, store.Names().Count);
        }
        finally
        {
            await sessions.StopAsync();
        }
    }

    [Fact]
    public void ReopeningDoesNotRestoreOldNamesOrPromoteCopiedSuggestions()
    {
        SeedLegacyCards("Chosen");
        using (var store = new HostStore(Database))
        {
            Assert.Equal(("Chosen", true), Assert.Single(store.Names()).Value);
            store.SaveName(_id, "Replacement", local: false);
            var card = store.Sessions().First();
            store.Save(card with { Sid = Guid.NewGuid(), ClaudeSessionId = Guid.NewGuid(), Title = "Copied suggestion" });
        }

        using var reopened = new HostStore(Database);
        Assert.Equal(("Replacement", false), Assert.Single(reopened.Names()).Value);
    }
}
