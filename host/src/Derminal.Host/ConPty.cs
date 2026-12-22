using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading.Channels;
using Microsoft.Win32.SafeHandles;

namespace Derminal.Host;

internal sealed class ConPty : IAsyncDisposable
{
    private readonly SafeFileHandle _job;
    private readonly SafeProcessHandle _process;
    private readonly FileStream _input;
    private readonly FileStream _output;
    private readonly nint _console;
    private readonly object _gate = new();
    private readonly Channel<PendingInput> _writes = Channel.CreateBounded<PendingInput>(new BoundedChannelOptions(16)
    {
        SingleReader = true,
        AllowSynchronousContinuations = false,
    });
    private readonly Task _writer;
    private readonly Task _reader;
    private Task? _close;

    private ConPty(SafeFileHandle job, SafeProcessHandle process, FileStream input, FileStream output, nint console,
        int pid, Action<byte[], int> append)
    {
        _job = job;
        _process = process;
        _input = input;
        _output = output;
        _console = console;
        Pid = pid;
        _reader = Dedicated(() => ReadOutput(append));
        _writer = Task.Run(WriteInputAsync);
        Exited = Dedicated(() =>
        {
            Native.Check(Native.WaitForSingleObject(_process, uint.MaxValue) == 0);
            Native.Check(Native.GetExitCodeProcess(_process, out int code));
            return code;
        });
    }

    public int Pid { get; }
    public Task<int> Exited { get; }

    public int[] JobProcessIds()
    {
        lock (_gate)
        {
            return _close is null ? Native.JobProcessIds(_job) : [];
        }
    }

    public bool Contains(Process process)
    {
        lock (_gate)
        {
            if (_close is not null || process.Id == Pid)
            {
                return false;
            }

            // A PID from a job snapshot may have been recycled. Verify the open process handle too.
            Native.Check(Native.IsProcessInJob(process.SafeHandle, _job, out bool member));
            return member;
        }
    }

    public static ConPty Start(string executable, string commandLine, string cwd, string environment,
        short cols, short rows, Action<byte[], int> append)
    {
        Native.Check(Native.CreatePipe(out var childInput, out var parentInput, 0, 0));
        SafeFileHandle? parentOutput = null;
        SafeFileHandle? job = null;
        SafeProcessHandle? process = null;
        FileStream? input = null;
        FileStream? output = null;
        nint console = 0;
        try
        {
            using (childInput)
            {
                Native.Check(Native.CreatePipe(out parentOutput, out var childOutput, 0, 0));
                using (childOutput)
                {
                    Marshal.ThrowExceptionForHR(Native.CreatePseudoConsole(new(cols, rows), childInput, childOutput, 0, out console));
                }
            }

            job = CreateJob();
            var info = Spawn(executable, commandLine, cwd, environment, console, job);
            process = new SafeProcessHandle(info.Process, ownsHandle: true);
            using var primaryThread = new SafeFileHandle(info.Thread, ownsHandle: true);
            input = new FileStream(parentInput, FileAccess.Write, bufferSize: 1, isAsync: false);
            output = new FileStream(parentOutput, FileAccess.Read, bufferSize: 1, isAsync: false);
            var pty = new ConPty(job, process, input, output, console, checked((int)info.ProcessId), append);
            if (Native.ResumeThread(primaryThread) == uint.MaxValue)
            {
                int error = Marshal.GetLastPInvokeError();
                pty.DisposeAsync().AsTask().GetAwaiter().GetResult();
                console = 0;
                throw new Win32Exception(error);
            }

            return pty;
        }
        catch
        {
            job?.Dispose();
            // Close the read end before the console. No reader can drain the pipe if startup fails.
            output?.Dispose();
            parentOutput?.Dispose();
            if (console != 0)
            {
                Native.ClosePseudoConsole(console);
            }

            input?.Dispose();
            parentInput.Dispose();
            process?.Dispose();
            throw;
        }
    }

    public Task<(string? Error, bool Written)> WriteAsync(Guid id, byte[] bytes, Func<bool> allowed)
    {
        var result = new TaskCompletionSource<(string?, bool)>(TaskCreationOptions.RunContinuationsAsynchronously);
        return _writes.Writer.TryWrite(new(id, bytes, allowed, result)) ? result.Task : Task.FromResult<(string?, bool)>(("input_busy", false));
    }

    public bool Resize(short cols, short rows)
    {
        lock (_gate)
        {
            return _close is null && Native.ResizePseudoConsole(_console, new(cols, rows)) >= 0;
        }
    }

    public ValueTask DisposeAsync()
    {
        lock (_gate)
        {
            return new(_close ??= CloseAsync());
        }
    }

    private async Task CloseAsync()
    {
        _writes.Writer.TryComplete();
        var closeConsole = Dedicated(() =>
        {
            Native.ClosePseudoConsole(_console);
            return true;
        });

        try
        {
            await Task.WhenAll(closeConsole, Exited).WaitAsync(TimeSpan.FromSeconds(4)).ConfigureAwait(false);
        }
        catch (TimeoutException)
        {
            // Terminate the job below to stop any child processes that ignored the console close request.
        }
        finally
        {
            Native.TerminateJobObject(_job, 1);
            _job.Dispose();
        }

        try
        {
            await Task.WhenAll(closeConsole, Exited, _writer, _reader).WaitAsync(TimeSpan.FromSeconds(4)).ConfigureAwait(false);
        }
        finally
        {
            _input.Dispose();
            _output.Dispose();
            _process.Dispose();
        }
    }

    private static SafeFileHandle CreateJob()
    {
        var job = Native.CreateJobObject(0, 0);
        try
        {
            Native.Check(!job.IsInvalid);
            Native.ConfigureJob(job);
            return job;
        }
        catch
        {
            job.Dispose();
            throw;
        }
    }

    private static unsafe Native.ProcessInfo Spawn(string executable, string commandLine, string cwd, string environment,
        nint console, SafeFileHandle job)
    {
        nuint size = 0;
        Native.InitializeProcThreadAttributeList(0, 2, 0, ref size);
        nint attributes = Marshal.AllocHGlobal(checked((nint)size));
        bool initialized = false;
        try
        {
            Native.Check(Native.InitializeProcThreadAttributeList(attributes, 2, 0, ref size));
            initialized = true;
            Native.Check(Native.UpdateProcThreadAttribute(attributes, 0, 0x00020016, console, (nuint)IntPtr.Size, 0, 0));
            nint jobHandle = job.DangerousGetHandle();
            // PROC_THREAD_ATTRIBUTE_JOB_LIST puts the child in the job at creation. Windows stops the child if the host crashes.
            Native.Check(Native.UpdateProcThreadAttribute(attributes, 0, 0x0002000D, (nint)(&jobHandle), (nuint)IntPtr.Size, 0, 0));
            // With STARTF_USESTDHANDLES and null handles, the pseudoconsole supplies all three streams.
            // Otherwise Windows can give the child the launcher's redirected handles instead.
            var startup = new Native.StartupInfoEx
            {
                Size = (uint)sizeof(Native.StartupInfoEx),
                Flags = 0x00000100, // STARTF_USESTDHANDLES
                Attributes = attributes,
            };
            var command = (commandLine + '\0').ToCharArray();
            fixed (char* mutableCommand = command)
            fixed (char* env = environment)
            {
                const uint flags = 0x00080000 | 0x00000400 | 0x00000004; // EXTENDED_STARTUPINFO_PRESENT, UNICODE_ENVIRONMENT, SUSPENDED
                // A launcher can pass down an ignore-Ctrl+C flag. Do not pass it on to the terminal.
                Native.Check(Native.SetConsoleCtrlHandler(0, false));
                Native.Check(Native.CreateProcess(executable, mutableCommand, 0, 0, false, flags, env, cwd, in startup, out var info));
                GC.KeepAlive(job);
                return info;
            }
        }
        finally
        {
            if (initialized)
            {
                Native.DeleteProcThreadAttributeList(attributes);
            }

            Marshal.FreeHGlobal(attributes);
        }
    }

    private bool ReadOutput(Action<byte[], int> append)
    {
        byte[] bytes = new byte[16 * 1024];
        try
        {
            int read;
            while ((read = _output.Read(bytes)) != 0)
            {
                append(bytes, read);
            }
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException)
        {
            // Stop reading when the pipe closes.
        }

        return true;
    }

    private async Task WriteInputAsync()
    {
        var dedupe = new InputDedupe();
        await foreach (var input in _writes.Reader.ReadAllAsync().ConfigureAwait(false))
        {
            string? failure = null;
            bool written = false;
            if (!input.Allowed())
            {
                failure = Exited.IsCompleted ? "not_running" : "not_controller";
            }
            else
            {
                try
                {
                    dedupe.Apply(input.Id, () =>
                    {
                        _input.Write(input.Bytes);
                        written = true;
                    });
                }
                catch (Exception ex) when (ex is IOException or ObjectDisposedException)
                {
                    failure = "not_running";
                }
            }

            input.Result.TrySetResult((failure, written));
        }
    }

    private static Task<T> Dedicated<T>(Func<T> run) => Task.Factory.StartNew(run, CancellationToken.None,
        TaskCreationOptions.LongRunning, TaskScheduler.Default);

    private sealed record PendingInput(Guid Id, byte[] Bytes, Func<bool> Allowed, TaskCompletionSource<(string?, bool)> Result);
}

internal static partial class Native
{
    public static void Check(bool ok)
    {
        if (!ok)
        {
            throw new Win32Exception(Marshal.GetLastPInvokeError());
        }
    }

    public static unsafe void ConfigureJob(SafeFileHandle job)
    {
        var limits = new ExtendedLimits { Basic = new BasicLimits { Flags = 0x00002000 } }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        Check(SetInformationJobObject(job, 9, (nint)(&limits), (uint)sizeof(ExtendedLimits)));
    }

    internal static unsafe int[] JobProcessIds(SafeFileHandle job)
    {
        // JobObjectBasicProcessIdList: two DWORD counts followed by an array of ULONG_PTRs.
        for (int capacity = 16; ; capacity *= 2)
        {
            byte[] buffer = new byte[8 + capacity * IntPtr.Size];
            fixed (byte* data = buffer)
            {
                if (!QueryInformationJobObject(job, 3, data, buffer.Length, 0))
                {
                    int error = Marshal.GetLastPInvokeError();
                    if (error == 234 && capacity < 65536) // ERROR_MORE_DATA
                    {
                        continue;
                    }

                    throw new Win32Exception(error);
                }

                int count = ((int*)data)[1];
                int[] ids = new int[count];
                for (int i = 0; i < count; i++)
                {
                    ids[i] = (int)((nuint*)(data + 8))[i];
                }

                return ids;
            }
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    internal readonly struct Coord(short x, short y)
    {
        public readonly short X = x;
        public readonly short Y = y;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct StartupInfoEx
    {
        public uint Size;
        public nint Reserved, Desktop, Title;
        public uint X, Y, XSize, YSize, XChars, YChars, FillAttribute, Flags;
        public ushort ShowWindow, ReservedSize;
        public nint ReservedData, StdIn, StdOut, StdErr, Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct ProcessInfo
    {
        public nint Process, Thread;
        public uint ProcessId, ThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimits
    {
        public long ProcessTime, JobTime;
        public uint Flags;
        public nuint MinWorkingSet, MaxWorkingSet;
        public uint ActiveProcessLimit;
        public nuint Affinity;
        public uint PriorityClass, SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ExtendedLimits
    {
        public BasicLimits Basic;
        public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes;
        public nuint ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool CreatePipe(out SafeFileHandle read, out SafeFileHandle write, nint security, uint size);

    [LibraryImport("kernel32.dll")]
    internal static partial int CreatePseudoConsole(Coord size, SafeFileHandle input, SafeFileHandle output, uint flags, out nint console);

    [LibraryImport("kernel32.dll")]
    internal static partial int ResizePseudoConsole(nint console, Coord size);

    [LibraryImport("kernel32.dll")]
    internal static partial void ClosePseudoConsole(nint console);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool InitializeProcThreadAttributeList(nint list, int count, int flags, ref nuint size);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool UpdateProcThreadAttribute(nint list, uint flags, nuint attribute, nint value, nuint size,
        nint previous, nint returnSize);

    [LibraryImport("kernel32.dll")]
    internal static partial void DeleteProcThreadAttributeList(nint list);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool SetConsoleCtrlHandler(nint handler, [MarshalAs(UnmanagedType.Bool)] bool add);

    [LibraryImport("kernel32.dll", EntryPoint = "CreateProcessW", StringMarshalling = StringMarshalling.Utf16, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static unsafe partial bool CreateProcess(string executable, char* commandLine, nint processAttributes, nint threadAttributes,
        [MarshalAs(UnmanagedType.Bool)] bool inheritHandles, uint flags, char* environment, string cwd,
        in StartupInfoEx startup, out ProcessInfo process);

    [LibraryImport("kernel32.dll", EntryPoint = "CreateJobObjectW", SetLastError = true)]
    internal static partial SafeFileHandle CreateJobObject(nint attributes, nint name);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetInformationJobObject(SafeFileHandle job, int infoClass, nint info, uint size);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static unsafe partial bool QueryInformationJobObject(SafeFileHandle job, int infoClass, byte* buffer, int size, nint length);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool IsProcessInJob(SafeProcessHandle process, SafeFileHandle job, [MarshalAs(UnmanagedType.Bool)] out bool member);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool TerminateJobObject(SafeFileHandle job, uint code);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    internal static partial uint ResumeThread(SafeFileHandle thread);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    internal static partial uint WaitForSingleObject(SafeProcessHandle handle, uint milliseconds);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static partial bool GetExitCodeProcess(SafeProcessHandle process, out int code);
}
