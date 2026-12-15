using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

namespace Derminal.Host;

internal static partial class ApprovedDirectory
{
    public static bool Contains(string approved, string requested)
    {
        string? root = Normalize(approved);
        string? cwd = Normalize(requested);
        if (root is null || cwd is null)
        {
            return false;
        }

        string prefix = Path.EndsInDirectorySeparator(root) ? root : root + Path.DirectorySeparatorChar;
        return cwd.Equals(root, StringComparison.OrdinalIgnoreCase) || cwd.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
    }

    public static string? Normalize(string? path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return null;
        }

        string value = path.Replace('/', '\\');
        if (!Path.IsPathFullyQualified(value) || value.StartsWith(@"\\?\", StringComparison.Ordinal) ||
            value.StartsWith(@"\\.\", StringComparison.Ordinal) || value.AsSpan(2).Contains(':'))
        {
            return null;
        }

        try
        {
            return Path.TrimEndingDirectorySeparator(Path.GetFullPath(value));
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or IOException)
        {
            return null;
        }
    }

    public static string? Resolve(string? path)
    {
        string? normalized = Normalize(path);
        if (normalized is null || !Directory.Exists(normalized))
        {
            return null;
        }

        // Resolve junctions and symbolic links before checking the list of approved directories.
        using var handle = CreateFile(normalized, 0, 7, 0, 3, 0x02000000, 0);
        if (handle.IsInvalid)
        {
            return null;
        }

        Span<char> buffer = stackalloc char[512];
        uint count = ReadFinalPath(handle, buffer);
        if (count >= buffer.Length && count < 32768)
        {
            buffer = new char[count];
            count = ReadFinalPath(handle, buffer);
        }

        if (count == 0 || count >= buffer.Length)
        {
            return null;
        }

        string final = new(buffer[..(int)count]);
        return final.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase)
            ? Normalize(@"\\" + final[8..])
            : final.StartsWith(@"\\?\", StringComparison.Ordinal) ? Normalize(final[4..]) : null;
    }

    [LibraryImport("kernel32.dll", EntryPoint = "CreateFileW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial SafeFileHandle CreateFile(string fileName, uint access, uint share, nint security,
        uint disposition, uint attributes, nint template);

    private static unsafe uint ReadFinalPath(SafeFileHandle handle, Span<char> buffer)
    {
        fixed (char* pointer = buffer)
        {
            return GetFinalPathNameByHandle(handle, pointer, (uint)buffer.Length, 0);
        }
    }

    [LibraryImport("kernel32.dll", EntryPoint = "GetFinalPathNameByHandleW")]
    private static unsafe partial uint GetFinalPathNameByHandle(SafeFileHandle handle, char* filePath, uint length, uint flags);
}

internal static class TailscaleAddress
{
    public static IPAddress? Current() => Select(NetworkInterface.GetAllNetworkInterfaces().SelectMany(adapter =>
        adapter.GetIPProperties().UnicastAddresses.Select(address => (adapter.Name, adapter.Description,
            adapter.OperationalStatus == OperationalStatus.Up, address.Address))));

    public static IPAddress? Select(IEnumerable<(string Name, string Description, bool Up, IPAddress Address)> addresses) =>
        addresses.Where(a => a.Up && (a.Name.Equals("Tailscale", StringComparison.OrdinalIgnoreCase) ||
            a.Description.StartsWith("Tailscale Tunnel", StringComparison.OrdinalIgnoreCase)) && IsTailnet(a.Address))
            .Select(static a => a.Address).OrderBy(static a => a.ToString(), StringComparer.Ordinal).FirstOrDefault();

    public static bool IsTailnet(IPAddress address)
    {
        if (address.AddressFamily != AddressFamily.InterNetwork)
        {
            return false;
        }

        Span<byte> bytes = stackalloc byte[4];
        return address.TryWriteBytes(bytes, out _) && bytes[0] == 100 && (bytes[1] & 0xC0) == 64;
    }
}
