using Microsoft.Data.Sqlite;

namespace Derminal.Host.Tests;

public sealed class LegacyAuditTests
{
    [Fact]
    public void OpenLimitsOldSignInAndPairingFailuresTogether()
    {
        var root = Directory.CreateTempSubdirectory("derminal-legacy-audit-");
        try
        {
            string path = Path.Combine(root.FullName, "host.db");
            using (new HostStore(path)) { }
            using var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = path, Pooling = false }.ToString());
            db.Open();
            using var command = db.CreateCommand();
            command.CommandText = """
                INSERT INTO audit(at, event) VALUES(CURRENT_TIMESTAMP, 'connect');
                WITH RECURSIVE entries(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM entries WHERE n < 1002)
                INSERT INTO audit(at, event) SELECT CURRENT_TIMESTAMP,
                    CASE WHEN n%2=0 THEN 'pair_denied' ELSE 'auth_failure' END FROM entries;
                """;
            command.ExecuteNonQuery();
            using var store = new HostStore(path);
            var log = store.AuditLog(2000);
            Assert.Equal(1001, log.Length);
            Assert.Equal("connect", log[^1].Event);
            Assert.Equal(4, log[^2].Id);
            Assert.Equal(1003, log[0].Id);
        }
        finally
        {
            root.Delete(recursive: true);
        }
    }
}
