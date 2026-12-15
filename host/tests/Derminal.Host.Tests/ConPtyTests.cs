using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;

namespace Derminal.Host.Tests;

[CollectionDefinition("Process standard handles", DisableParallelization = true)]
public sealed class ProcessStandardHandles;

[Collection("Process standard handles")]
public sealed partial class ConPtyTests
{
    [Fact]
    public async Task ChildUsesPtyStandardStreamsWhenParentIsRedirected()
    {
        var directory = Directory.CreateTempSubdirectory("derminal-pty-");
        try
        {
            const string script = """
                $streams = @([Console]::IsInputRedirected, [Console]::IsOutputRedirected, [Console]::IsErrorRedirected) -join ','
                [IO.File]::WriteAllText([IO.Path]::GetFullPath('streams.txt'), $streams)
                if ($streams -ne 'False,False,False') { exit 42 }
                [Console]::WriteLine('PTY_STDOUT')
                [Console]::Error.WriteLine('PTY_STDERR')
                if ([Console]::ReadLine() -ne 'fixture input') { exit 43 }
                exit 0
                """;
            string executable = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
            string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
            var ring = new ByteRing(4096);
            int exit;
            await using (var pty = StartWithRedirectedParent(executable,
                $"\"{executable}\" -NoProfile -NonInteractive -EncodedCommand {encoded}", directory.FullName, ring))
            {
                Assert.Null(await pty.WriteAsync(Guid.NewGuid(), "fixture input\r"u8.ToArray(), static () => true)
                    .WaitAsync(TimeSpan.FromSeconds(10)));
                exit = await pty.Exited.WaitAsync(TimeSpan.FromSeconds(10));
            }

            Assert.Equal("False,False,False", await File.ReadAllTextAsync(Path.Combine(directory.FullName, "streams.txt")));
            Assert.Equal(0, exit);
            string output = Encoding.UTF8.GetString(ring.Read(0, 4096).Data);
            Assert.Contains("PTY_STDOUT", output, StringComparison.Ordinal);
            Assert.Contains("PTY_STDERR", output, StringComparison.Ordinal);
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    private static ConPty StartWithRedirectedParent(string executable, string arguments, string cwd, ByteRing ring)
    {
        using var input = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
        using var output = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
        int[] streams = [-10, -11, -12];
        nint[] original = streams.Select(GetStdHandle).ToArray();
        try
        {
            for (int i = 0; i < streams.Length; i++)
            {
                var handle = i == 0 ? input.ClientSafePipeHandle : output.ClientSafePipeHandle;
                Native.Check(SetStdHandle(streams[i], handle.DangerousGetHandle()));
            }

            return ConPty.Start(executable, arguments, cwd, ClaudeCommand.EnvironmentBlock(Guid.NewGuid(), 0, []),
                120, 30, (bytes, length) => ring.Append(bytes.AsSpan(0, length)));
        }
        finally
        {
            for (int i = 0; i < streams.Length; i++)
            {
                Native.Check(SetStdHandle(streams[i], original[i]));
            }
        }
    }

    [LibraryImport("kernel32.dll")]
    private static partial nint GetStdHandle(int stream);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetStdHandle(int stream, nint handle);
}
