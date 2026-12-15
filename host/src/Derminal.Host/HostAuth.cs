using System.Net;
using System.Security.Cryptography;
using System.Text;

namespace Derminal.Host;

internal static class HostAuth
{
    public static byte[] NewToken() => Encoding.ASCII.GetBytes(Convert.ToHexString(RandomNumberGenerator.GetBytes(32)));

    public static bool VerifyToken(ReadOnlySpan<byte> secret, string? supplied) =>
        supplied is not null && CryptographicOperations.FixedTimeEquals(secret, Encoding.UTF8.GetBytes(supplied));

    public static bool VerifyDevice(ReadOnlySpan<byte> secret, string deviceId, string nonce, ReadOnlySpan<byte> supplied)
    {
        Span<byte> expected = stackalloc byte[32];
        HMACSHA256.HashData(secret, Encoding.UTF8.GetBytes($"derminal-auth-v1|{deviceId}|{nonce}"), expected);
        return CryptographicOperations.FixedTimeEquals(expected, supplied);
    }

    public static byte[]? Decode32(string? value, bool allowHex = false)
    {
        if (value is null)
        {
            return null;
        }

        byte[] bytes = new byte[32];
        if (allowHex && value.Length == 64)
        {
            return Convert.FromHexString(value, bytes, out _, out int decoded) == System.Buffers.OperationStatus.Done && decoded == bytes.Length
                ? bytes : null;
        }

        return Convert.TryFromBase64String(value, bytes, out int count) && count == bytes.Length ? bytes : null;
    }
}

internal sealed class AuthFailures
{
    private static readonly TimeSpan Window = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan Ban = TimeSpan.FromMinutes(5);
    private readonly object _gate = new();
    private readonly Dictionary<IPAddress, Attempts> _attempts = [];
    private DateTimeOffset _cleanedAt;

    public bool Blocked(IPAddress ip, DateTimeOffset now)
    {
        lock (_gate)
        {
            SweepExpired(now);
            return _attempts.TryGetValue(ip, out var attempts) && attempts.BlockedUntil > now;
        }
    }

    public void Fail(IPAddress ip, DateTimeOffset now)
    {
        lock (_gate)
        {
            SweepExpired(now);
            if (!_attempts.TryGetValue(ip, out var record))
            {
                _attempts[ip] = record = new();
            }

            if (record.BlockedUntil > now)
            {
                return;
            }

            while (record.Recent.TryPeek(out var oldest) && now - oldest >= Window)
            {
                record.Recent.Dequeue();
            }

            record.Recent.Enqueue(now);
            if (record.Recent.Count >= 5)
            {
                record.Recent.Clear();
                record.BlockedUntil = now + Ban;
            }
        }
    }

    private void SweepExpired(DateTimeOffset now)
    {
        if (now - _cleanedAt < Window)
        {
            return;
        }

        foreach (var (address, attempts) in _attempts.ToArray())
        {
            if (attempts.BlockedUntil <= now && !attempts.Recent.Any(t => now - t < Window))
            {
                _attempts.Remove(address);
            }
        }

        _cleanedAt = now;
    }

    private sealed class Attempts
    {
        public Queue<DateTimeOffset> Recent { get; } = new();
        public DateTimeOffset BlockedUntil { get; set; }
    }
}

internal sealed class PairingCodes
{
    private const string Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    private readonly Dictionary<string, DateTimeOffset> _offers = new(StringComparer.Ordinal);

    public (string Code, DateTimeOffset ExpiresAt) Issue(DateTimeOffset now)
    {
        lock (_offers)
        {
            foreach (var (expiredCode, expiry) in _offers.ToArray())
            {
                if (expiry <= now)
                {
                    _offers.Remove(expiredCode);
                }
            }

            // Keep the local user's 64 newest unexpired pairing offers.
            if (_offers.Count >= 64)
            {
                _offers.Remove(_offers.MinBy(static x => x.Value).Key);
            }

            Span<char> code = stackalloc char[26];
            int cursor = 0;
            int bits = 0;
            int accum = 0;
            foreach (byte b in RandomNumberGenerator.GetBytes(16))
            {
                accum = (accum << 8) | b;
                bits += 8;
                while (bits >= 5)
                {
                    bits -= 5;
                    code[cursor++] = Alphabet[(accum >> bits) & 31];
                }
            }

            code[cursor] = Alphabet[(accum << (5 - bits)) & 31];
            string value = new(code);
            var expires = now.AddMinutes(5);
            _offers.Add(value, expires);
            return (value, expires);
        }
    }

    public bool Burn(string? code, DateTimeOffset now)
    {
        lock (_offers)
        {
            return code is { Length: 26 } && _offers.Remove(code, out var expires) && now < expires;
        }
    }

    public void Clear()
    {
        lock (_offers)
        {
            _offers.Clear();
        }
    }
}
