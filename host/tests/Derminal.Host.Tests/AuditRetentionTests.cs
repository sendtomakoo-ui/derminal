using Microsoft.Data.Sqlite;

namespace Derminal.Host.Tests;

public sealed class AuditRetentionTests
{
    [Theory]
    [InlineData(9999)]
    [InlineData(10003)]
    public void AuditRetainsNewestTenThousandOnOpenAndInsert(int existing)
    {
        var directory = Directory.CreateTempSubdirectory("derminal-audit-");
        try
        {
            string path = Path.Combine(directory.FullName, "host.db");
            using (new HostStore(path)) { }
            using var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = path, Pooling = false }.ToString());
            db.Open();
            using var command = db.CreateCommand();
            // Seed a legacy log with gaps: retention counts rows, not the span of their IDs.
            command.CommandText = """
                WITH RECURSIVE entries(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM entries WHERE n < $count)
                INSERT INTO audit(id, at, event) SELECT 2*n, CURRENT_TIMESTAMP, 'connect' FROM entries;
                """;
            command.Parameters.AddWithValue("$count", existing);
            command.ExecuteNonQuery();
            using var store = new HostStore(path);
            command.CommandText = "SELECT COUNT(*) FROM audit";
            Assert.Equal(Math.Min(10000, existing), (long)command.ExecuteScalar()!);
            store.Audit("connect", null, null, null);
            store.Audit("disconnect", null, null, null);
            Assert.Equal(10000L, (long)command.ExecuteScalar()!);
            command.CommandText = "SELECT MIN(id) FROM audit";
            Assert.Equal(2L * (existing + 3 - 10000), (long)command.ExecuteScalar()!);
            command.CommandText = "SELECT event FROM audit ORDER BY id DESC LIMIT 1";
            Assert.Equal("disconnect", command.ExecuteScalar());
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }
}
