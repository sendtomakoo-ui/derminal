using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Derminal.Host;

internal sealed class HostStore : IDisposable
{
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
                    sid TEXT PRIMARY KEY, claude_session_id TEXT NOT NULL, metadata TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS IX_sessions_claude ON sessions(claude_session_id);
                CREATE TABLE IF NOT EXISTS audit (
                    id INTEGER PRIMARY KEY AUTOINCREMENT, at TEXT NOT NULL, event TEXT NOT NULL,
                    device_id TEXT, sid TEXT, ip TEXT);
                CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY CHECK(id = 1), value TEXT NOT NULL);
                """);
        }
        catch
        {
            _db.Dispose();
            throw;
        }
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
        ("$metadata", JsonSerializer.Serialize(item with { Controller = null, ControllerConnectionId = null, Offset = 0 }, WireJson.Options)));

    public void Remove(Guid sid) => Execute("DELETE FROM sessions WHERE sid=$sid", ("$sid", sid));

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

    public void Audit(string @event, string? deviceId, Guid? sid, string? ip) => Execute("""
        INSERT INTO audit(at, event, device_id, sid, ip) VALUES($at, $event, $device, $sid, $ip)
        """, ("$at", DateTimeOffset.UtcNow), ("$event", @event), ("$device", deviceId), ("$sid", sid), ("$ip", ip));

    public AuditItem[] AuditLog(int limit)
    {
        lock (_gate)
        {
            using var query = Command("SELECT id, at, event, device_id, sid, ip FROM audit ORDER BY id DESC LIMIT $limit", ("$limit", limit));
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
internal sealed record SessionItem(Guid Sid, Guid ClaudeSessionId, string Title, string Cwd, string Group, bool Pinned,
    string Kind, string Status, DateTimeOffset StartedAt, DateTimeOffset LastActivityAt, int? ExitCode,
    string? Model, TokenUsage? Usage, string? Controller, int Cols, int Rows, ulong Offset, string? Reason = null,
    Guid? ControllerConnectionId = null);
