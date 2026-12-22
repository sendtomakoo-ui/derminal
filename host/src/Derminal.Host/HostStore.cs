using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Data.Sqlite;

namespace Derminal.Host;

internal sealed class HostStore : IDisposable
{
    private const int AuditLimit = 10_000;
    // Anyone who can reach a listener can cause failures, so they may fill only this share of the log.
    private const int FailureLimit = 1_000;
    private const string TrimFailures = """
        DELETE FROM audit WHERE event IN ('auth_failure', 'pair_denied') AND id <= (
            SELECT id FROM audit WHERE event IN ('auth_failure', 'pair_denied') ORDER BY id DESC LIMIT 1 OFFSET $limit)
        """;
    private int _auditCount;
    private readonly SqliteConnection _db;
    private readonly object _gate = new();

    public HostStore(string path)
    {
        var connectionString = new SqliteConnectionStringBuilder { DataSource = path, Pooling = false };
        _db = new(connectionString.ToString());
        try
        {
            _db.Open();
            Execute("""
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                PRAGMA secure_delete=ON;
                CREATE TABLE IF NOT EXISTS devices (
                    device_id TEXT PRIMARY KEY, device_name TEXT NOT NULL, platform TEXT NOT NULL,
                    secret BLOB NOT NULL, read_only INTEGER NOT NULL, created_at TEXT NOT NULL, last_seen_at TEXT);
                CREATE TABLE IF NOT EXISTS sessions (
                    sid TEXT PRIMARY KEY, claude_session_id TEXT, metadata TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS IX_sessions_claude ON sessions(claude_session_id);
                CREATE TABLE IF NOT EXISTS audit (
                    id INTEGER PRIMARY KEY AUTOINCREMENT, at TEXT NOT NULL, event TEXT NOT NULL,
                    device_id TEXT, sid TEXT, ip TEXT);
                CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY CHECK(id = 1), value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS theme (id INTEGER PRIMARY KEY CHECK(id = 1), value TEXT NOT NULL);
                """);
            MigrateSessions();
            MigrateNames();
            // Trim legacy logs once. This store is the only writer; subsequent inserts evict by primary key.
            Execute(TrimFailures, ("$limit", FailureLimit));
            Execute("DELETE FROM audit WHERE id <= (SELECT id FROM audit ORDER BY id DESC LIMIT 1 OFFSET $limit)",
                ("$limit", AuditLimit));
            using var count = Command("SELECT COUNT(*) FROM audit");
            _auditCount = (int)(long)count.ExecuteScalar()!;
        }
        catch
        {
            _db.Dispose();
            throw;
        }
    }

    private void MigrateSessions()
    {
        using var query = Command("SELECT [notnull] FROM pragma_table_info('sessions') WHERE name='claude_session_id'");
        if (query.ExecuteScalar() is not 1L)
        {
            return;
        }

        // Rebuild the legacy table and restore all explicit indexes. The primary key recreates its own index.
        using var transaction = _db.BeginTransaction();
        query.Transaction = transaction;
        query.CommandText = "SELECT sql FROM sqlite_schema WHERE type='index' AND tbl_name='sessions' AND sql IS NOT NULL";
        var indexes = new List<string>();
        using (var rows = query.ExecuteReader())
        {
            while (rows.Read())
            {
                indexes.Add(rows.GetString(0));
            }
        }

        query.CommandText = """
            CREATE TABLE sessions_new (sid TEXT PRIMARY KEY, claude_session_id TEXT, metadata TEXT NOT NULL);
            INSERT INTO sessions_new SELECT sid, claude_session_id, metadata FROM sessions;
            DROP TABLE sessions;
            ALTER TABLE sessions_new RENAME TO sessions;
            """;
        query.ExecuteNonQuery();
        foreach (string index in indexes)
        {
            query.CommandText = index;
            query.ExecuteNonQuery();
        }

        transaction.Commit();
    }

    private void MigrateNames()
    {
        using var query = Command("SELECT 1 FROM sqlite_schema WHERE type='table' AND name='names'");
        if (query.ExecuteScalar() is not null)
        {
            return;
        }

        // Before 1.3, a non-folder card title was always chosen in DERMINAL. Later cards can copy AI suggestions.
        var cards = Sessions();
        using var transaction = _db.BeginTransaction();
        query.Transaction = transaction;
        query.CommandText = "CREATE TABLE names (claude_session_id TEXT PRIMARY KEY, title TEXT NOT NULL, local INTEGER NOT NULL)";
        query.ExecuteNonQuery();
        query.CommandText = "INSERT INTO names(claude_session_id, title, local) VALUES($id, $title, 1)";
        foreach (var group in cards.Where(item => item.ClaudeSessionId is not null).GroupBy(item => item.ClaudeSessionId))
        {
            var latest = group.MaxBy(item => item.LastActivityAt)!;
            if (!latest.HasAutomaticTitle())
            {
                query.Parameters.Clear();
                query.Parameters.AddWithValue("$id", group.Key);
                query.Parameters.AddWithValue("$title", latest.Title);
                query.ExecuteNonQuery();
            }
        }

        transaction.Commit();
    }

    public SessionItem[] Sessions()
    {
        lock (_gate)
        {
            using var query = Command("SELECT metadata FROM sessions");
            using var rows = query.ExecuteReader();
            var list = new List<SessionItem>();
            while (rows.Read())
            {
                if (JsonSerializer.Deserialize<SessionItem>(rows.GetString(0), WireJson.Options) is { } item)
                {
                    list.Add(item);
                }
            }

            return list.ToArray();
        }
    }

    public void Save(SessionItem item) => Execute("""
        INSERT INTO sessions(sid, claude_session_id, metadata) VALUES($sid, $claude, $metadata)
        ON CONFLICT(sid) DO UPDATE SET claude_session_id=excluded.claude_session_id, metadata=excluded.metadata
        """, ("$sid", item.Sid), ("$claude", item.ClaudeSessionId),
        ("$metadata", JsonSerializer.Serialize(item with { Controller = null, ControllerConnectionId = null, ControllerName = null, Offset = 0 }, WireJson.Options)));

    public void Remove(Guid sid) => Execute("DELETE FROM sessions WHERE sid=$sid", ("$sid", sid));

    // Names the user chose, kept by conversation so they outlast the session card.
    public Dictionary<Guid, (string Title, bool Local)> Names()
    {
        lock (_gate)
        {
            using var query = Command("SELECT claude_session_id, title, local FROM names");
            using var rows = query.ExecuteReader();
            var names = new Dictionary<Guid, (string, bool)>();
            while (rows.Read())
            {
                names[rows.GetGuid(0)] = (rows.GetString(1), rows.GetBoolean(2));
            }

            return names;
        }
    }

    public void SaveName(Guid conversation, string title, bool local) => Execute("""
        INSERT INTO names(claude_session_id, title, local) VALUES($id, $title, $local)
        ON CONFLICT(claude_session_id) DO UPDATE SET title=excluded.title, local=excluded.local
        """, ("$id", conversation), ("$title", title), ("$local", local));

    public HostSettings Settings()
    {
        lock (_gate)
        {
            using var query = Command("SELECT value FROM settings WHERE id=1");
            return query.ExecuteScalar() is string json && JsonSerializer.Deserialize<HostSettings>(json, WireJson.Options) is { } settings
                ? settings with { Startup = HostFiles.StartupEnabled() }
                : new([], 4 * 1024 * 1024, HostFiles.StartupEnabled());
        }
    }

    public void Save(HostSettings settings) => Execute("""
        INSERT INTO settings(id, value) VALUES(1,$value) ON CONFLICT(id) DO UPDATE SET value=excluded.value
        """, ("$value", JsonSerializer.Serialize(settings, WireJson.Options)));

    public JsonElement Theme()
    {
        lock (_gate)
        {
            using var query = Command("SELECT value FROM theme WHERE id=1");
            return JsonElement.Parse(query.ExecuteScalar() as string ?? "null");
        }
    }

    public void SaveTheme(string json)
    {
        lock (_gate)
        {
            using var transaction = _db.BeginTransaction();
            using var command = Command("""
                INSERT INTO theme(id, value) VALUES(1,$value) ON CONFLICT(id) DO UPDATE SET value=excluded.value
                """, ("$value", json));
            command.Transaction = transaction;
            command.ExecuteNonQuery();
            transaction.Commit();
        }
    }

    public void AddDevice(DeviceItem device, byte[] secret) => Execute("""
        INSERT INTO devices(device_id, device_name, platform, secret, read_only, created_at, last_seen_at)
        VALUES($id, $name, $platform, $secret, $read, $at, NULL)
        """, ("$id", device.DeviceId), ("$name", device.DeviceName), ("$platform", device.Platform),
        ("$secret", HostFiles.Encrypt(secret)), ("$read", device.ReadOnly), ("$at", device.CreatedAt));

    public (bool ReadOnly, byte[] Secret)? LoadDevice(Guid deviceId)
    {
        lock (_gate)
        {
            using var query = Command("SELECT read_only, secret FROM devices WHERE device_id=$id", ("$id", deviceId));
            using var rows = query.ExecuteReader();
            return rows.Read() ? (rows.GetBoolean(0), HostFiles.Decrypt(rows.GetFieldValue<byte[]>(1))) : null;
        }
    }

    public string? DeviceName(Guid deviceId)
    {
        lock (_gate)
        {
            using var query = Command("SELECT device_name FROM devices WHERE device_id=$id", ("$id", deviceId));
            return query.ExecuteScalar() as string;
        }
    }

    public DeviceItem[] Devices()
    {
        lock (_gate)
        {
            using var query = Command("SELECT device_id, device_name, platform, read_only, created_at, last_seen_at FROM devices ORDER BY created_at DESC");
            using var rows = query.ExecuteReader();
            var items = new List<DeviceItem>();
            while (rows.Read())
            {
                items.Add(new(rows.GetGuid(0), rows.GetString(1), rows.GetString(2), rows.GetBoolean(3), rows.GetDateTimeOffset(4),
                    rows.IsDBNull(5) ? null : rows.GetDateTimeOffset(5)));
            }

            return items.ToArray();
        }
    }

    public bool Revoke(Guid deviceId)
    {
        lock (_gate)
        {
            bool removed = Execute("DELETE FROM devices WHERE device_id=$id", ("$id", deviceId)) != 0;
            if (removed)
            {
                Execute("PRAGMA wal_checkpoint(TRUNCATE)");
            }

            return removed;
        }
    }

    public bool SetReadOnly(Guid deviceId, bool value) =>
        Execute("UPDATE devices SET read_only=$read WHERE device_id=$id", ("$id", deviceId), ("$read", value)) != 0;

    public void Seen(Guid deviceId) => Execute("UPDATE devices SET last_seen_at=$at WHERE device_id=$id",
        ("$at", DateTimeOffset.UtcNow), ("$id", deviceId));

    public void Audit(string @event, string? deviceId, Guid? sid, string? ip)
    {
        lock (_gate)
        {
            bool failure = @event is "auth_failure" or "pair_denied";
            using var transaction = failure || _auditCount == AuditLimit ? _db.BeginTransaction() : null;
            using var command = Command("""
                INSERT INTO audit(at, event, device_id, sid, ip) VALUES($at, $event, $device, $sid, $ip)
                """, ("$at", DateTimeOffset.UtcNow), ("$event", @event), ("$device", deviceId), ("$sid", sid), ("$ip", ip));
            command.Transaction = transaction;
            command.ExecuteNonQuery();
            int removed = 0;
            if (failure)
            {
                command.CommandText = TrimFailures;
                command.Parameters.AddWithValue("$limit", FailureLimit);
                removed = command.ExecuteNonQuery();
            }

            if (removed == 0 && _auditCount == AuditLimit)
            {
                command.CommandText = "DELETE FROM audit WHERE id = (SELECT MIN(id) FROM audit)";
                removed = command.ExecuteNonQuery();
            }

            transaction?.Commit();
            _auditCount += 1 - removed;
        }
    }

    public AuditItem[] AuditLog(int limit, long? before = null)
    {
        lock (_gate)
        {
            using var query = Command("""
                SELECT id, at, event, device_id, sid, ip FROM audit
                WHERE $before IS NULL OR id < $before ORDER BY id DESC LIMIT $limit
                """, ("$before", before), ("$limit", limit));
            using var rows = query.ExecuteReader();
            var items = new List<AuditItem>();
            while (rows.Read())
            {
                items.Add(new(rows.GetInt64(0), rows.GetDateTimeOffset(1), rows.GetString(2),
                    rows.IsDBNull(3) ? null : rows.GetString(3), rows.IsDBNull(4) ? null : rows.GetGuid(4), rows.IsDBNull(5) ? null : rows.GetString(5)));
            }

            return items.ToArray();
        }
    }

    public void Dispose() => _db.Dispose();

    private int Execute(string sql, params (string Name, object? Value)[] parameters)
    {
        lock (_gate)
        {
            using var command = Command(sql, parameters);
            return command.ExecuteNonQuery();
        }
    }

    private SqliteCommand Command(string sql, params (string Name, object? Value)[] parameters)
    {
        var command = _db.CreateCommand();
        command.CommandText = sql;
        foreach (var (name, value) in parameters)
        {
            command.Parameters.AddWithValue(name, value ?? DBNull.Value);
        }

        return command;
    }
}

internal sealed record HostSettings(string[] ApprovedDirs, int ScrollbackBytes, bool Startup);
internal sealed record DeviceItem(Guid DeviceId, string DeviceName, string Platform, bool ReadOnly, DateTimeOffset CreatedAt, DateTimeOffset? LastSeenAt);
internal sealed record AuditItem(long Id, DateTimeOffset At, string Event, string? DeviceId, Guid? Sid, string? Ip);
internal sealed record SessionItem(Guid Sid, [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] Guid? ClaudeSessionId,
    string Title, string Cwd, string Group, bool Pinned,
    string Kind, string Status, DateTimeOffset StartedAt, DateTimeOffset LastActivityAt, int? ExitCode,
    string? Model, TokenUsage? Usage, string? Controller, int Cols, int Rows, ulong Offset, string? Reason = null,
    Guid? ControllerConnectionId = null, string? Activity = null, string? ControllerName = null, string? SavedTitle = null)
{
    // SessionStart may have changed a shell's cwd since the profile folder supplied its title.
    public bool HasAutomaticTitle() => Title == Path.GetFileName(Cwd) || Title == Cwd ||
        (Kind == "powershell" && Title == Path.GetFileName(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)));
}
