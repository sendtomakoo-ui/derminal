using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Security.Principal;
using System.Text.Json;
using Microsoft.Win32;

namespace Derminal.Host;

internal static class HostFiles
{
    public static string Root => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DERMINAL");
    public static string EndpointFile => Path.Combine(Root, "host.json");
    public static string DatabaseFile => Path.Combine(Root, "derminal.db");
    public static string HooksFile => Path.Combine(Root, "hooks.json");
    private static string CertificateFile => Path.Combine(Root, "cert.pfx.dpapi");

    public static void Initialize()
    {
        using var identity = WindowsIdentity.GetCurrent();
        var sid = identity.User ?? throw new InvalidOperationException("No Windows user SID is available.");
        var directory = new DirectoryInfo(Root);
        var security = new DirectorySecurity();
        security.SetOwner(sid);
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        if (directory.Exists)
        {
            directory.SetAccessControl(security);
        }
        else
        {
            directory.Create(security);
        }

        Directory.CreateDirectory(Path.Combine(Root, "logs"));
    }

    public static X509Certificate2 LoadCertificate(string? path = null)
    {
        path ??= CertificateFile;
        if (File.Exists(path))
        {
            return Import(Decrypt(File.ReadAllBytes(path)));
        }

        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var request = new CertificateRequest("CN=DERMINAL", key, HashAlgorithmName.SHA256);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(new OidCollection { new("1.3.6.1.5.5.7.3.1") }, false));
        using var created = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddYears(10));
        byte[] pfx = created.Export(X509ContentType.Pfx);
        SaveAtomic(path, Encrypt(pfx));
        return Import(pfx);
    }

    public static void WriteEndpoint(int port, byte[] token) => SaveAtomic(EndpointFile,
        JsonSerializer.SerializeToUtf8Bytes(new EndpointInfo(port, Encrypt(token)), WireJson.Options));

    public static (int Port, byte[] Token) ReadEndpoint()
    {
        using var input = File.OpenRead(EndpointFile);
        var endpoint = JsonSerializer.Deserialize<EndpointInfo>(input, WireJson.Options);
        if (endpoint is null || endpoint.Port is <= 0 or > 65535 || endpoint.Token is not { Length: > 0 })
        {
            throw new InvalidDataException("Invalid local host endpoint.");
        }

        return (endpoint.Port, Decrypt(endpoint.Token));
    }

    public static byte[] Encrypt(byte[] data) => ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser);
    public static byte[] Decrypt(byte[] data) => ProtectedData.Unprotect(data, null, DataProtectionScope.CurrentUser);

    public static void SaveAtomic(string path, byte[] data)
    {
        string next = path + ".new";
        try
        {
            File.WriteAllBytes(next, data);
            File.Move(next, path, overwrite: true);
        }
        finally
        {
            TryDelete(next);
        }
    }

    public static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Another process can still have the file open.
        }
    }

    public static bool StartupEnabled()
    {
        using var run = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
        return run?.GetValue("DERMINAL Host") is string { Length: > 0 };
    }

    public static void SetStartup(bool enabled)
    {
        using var run = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
        if (enabled)
        {
            run.SetValue("DERMINAL Host", $"\"{Environment.ProcessPath}\"", RegistryValueKind.String);
        }
        else
        {
            run.DeleteValue("DERMINAL Host", throwOnMissingValue: false);
        }
    }

    private static X509Certificate2 Import(byte[] pfx)
    {
        try
        {
            // Schannel cannot use an ephemeral key from a PFX for TLS.
            // Without PersistKeySet, Windows keeps the imported user key for the lifetime of the certificate.
            // DPAPI encrypts the PFX on disk.
            return X509CertificateLoader.LoadPkcs12(pfx, null, X509KeyStorageFlags.UserKeySet);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(pfx);
        }
    }

    private sealed record EndpointInfo(int Port, byte[] Token);
}

internal sealed class HostLog(string? directory = null)
{
    private readonly object _gate = new();
    private readonly string _path = Path.Combine(directory ?? Path.Combine(HostFiles.Root, "logs"), "host.log");

    public void Write(string code, Exception? error = null)
    {
        lock (_gate)
        {
            try
            {
                if (new FileInfo(_path) is { Exists: true, Length: >= 1024 * 1024 })
                {
                    for (int i = 2; i >= 1; i--)
                    {
                        var previous = $"{_path}.{i}";
                        if (File.Exists(previous))
                        {
                            File.Move(previous, $"{_path}.{i + 1}", overwrite: true);
                        }
                    }

                    File.Move(_path, _path + ".1", overwrite: true);
                }

                // Log only the exception type and error code. Messages and stack traces can contain requests, paths, or CLI data.
                string detail = error is null ? string.Empty : $" {error.GetType().Name} 0x{error.HResult:X8}";
                File.AppendAllText(_path, $"{DateTimeOffset.UtcNow:O} {code}{detail}{Environment.NewLine}");
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Keep terminals running if the host cannot write to the log.
            }
        }
    }
}

internal static partial class ParentConsole
{
    public static void AttachIfNeeded()
    {
        if (GetStdHandle(-11) is 0 or -1)
        {
            AttachConsole(uint.MaxValue);
        }
    }

    [LibraryImport("kernel32.dll")]
    private static partial nint GetStdHandle(int handle);

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AttachConsole(uint processId);
}
