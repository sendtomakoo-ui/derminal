[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$AcceptUnrestorable,
    [ValidateRange(1, 3600)][int]$TimeoutSeconds = 20,
    [ValidateNotNullOrEmpty()][string]$InstallerPath,
    [ValidateNotNullOrEmpty()][string]$LogPath
)

$ErrorActionPreference = 'Stop'
if ($LogPath) {
    # Keep the same PID for the ancestry guard and preserve the reset's exit code.
    $null = $PSBoundParameters.Remove('LogPath')
    try { & $PSCommandPath @PSBoundParameters *>&1 | Tee-Object -LiteralPath $LogPath }
    catch { $_.Exception.Message | Out-File -LiteralPath $LogPath -Append; throw }
    exit $LASTEXITCODE
}
if ($InstallerPath) {
    $file = Get-Item -LiteralPath $InstallerPath
    if ($file -isnot [IO.FileInfo] -or $file.Extension -ne '.exe') { throw 'InstallerPath must point to a Setup executable.' }
    $InstallerPath = $file.FullName
    # Allow the detached launcher to return before taking the process snapshot.
    if (!$DryRun) { Start-Sleep -Seconds 5 }
}
$dataDir = Join-Path $env:LOCALAPPDATA 'DERMINAL'
$liveStates = 'starting', 'running', 'working', 'waiting', 'approval'
Add-Type -AssemblyName System.Security

function Test-Ccr {
    $tcp = [Net.Sockets.TcpClient]::new()
    try { return $tcp.ConnectAsync('127.0.0.1', 3456).Wait(2000) -and $tcp.Connected }
    catch { return $false }
    finally { $tcp.Dispose() }
}

function Send-Message($Socket, $Message) {
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Message -Compress))
    $timeout = [Threading.CancellationTokenSource]::new(5000)
    try {
        $null = $Socket.SendAsync([ArraySegment[byte]]::new($bytes), 'Text', $true, $timeout.Token).GetAwaiter().GetResult()
    } finally { $timeout.Dispose() }
}

function Receive-Reply($Socket, $Types, $RequestId) {
    $timeout = [Threading.CancellationTokenSource]::new(15000)
    $buffer = [ArraySegment[byte]]::new([byte[]]::new(16384))
    $body = [IO.MemoryStream]::new()
    try {
        do {
            $body.SetLength(0)
            do {
                $frame = $Socket.ReceiveAsync($buffer, $timeout.Token).GetAwaiter().GetResult()
                if ($frame.MessageType -ne 'Text') { throw 'Unexpected DERMINAL WebSocket frame.' }
                $body.Write($buffer.Array, 0, $frame.Count)
                if ($body.Length -gt 16MB) { throw 'DERMINAL response too large.' }
            } until ($frame.EndOfMessage)
            $reply = [Text.Encoding]::UTF8.GetString($body.ToArray()) | ConvertFrom-Json
            if ($reply.t -eq 'auth_fail') { throw 'DERMINAL local authentication failed.' }
            # Session updates can precede the correlated created/error reply.
        } until ($reply.t -in $Types -and (!$RequestId -or $reply.id -eq $RequestId))
        return $reply
    } finally { $body.Dispose(); $timeout.Dispose() }
}

function Read-Snapshot($Socket) {
    do {
        $page = Receive-Reply $Socket 'sessions'
        if ($page.items -isnot [array]) { throw 'Invalid DERMINAL session list.' }
        $page.items
    } while ($page.more)
}

function Open-Derminal {
    $socket = [Net.WebSockets.ClientWebSocket]::new()
    $timeout = [Threading.CancellationTokenSource]::new(5000)
    try {
        $endpoint = Get-Content -LiteralPath (Join-Path $dataDir 'host.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $port = [int]$endpoint.port
        if ($port -lt 1 -or $port -gt 65535) { throw 'Invalid host port.' }
        $secret = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($endpoint.token), $null, 'CurrentUser')
        $socket.Options.Proxy = [Net.WebProxy]::new()
        $null = $socket.ConnectAsync("ws://127.0.0.1:$port/v1", $timeout.Token).GetAwaiter().GetResult()
        Send-Message $socket @{ t = 'local_auth'; token = [Text.Encoding]::UTF8.GetString($secret); clientCapabilities = @('snapshot_pages') }
        $auth = Receive-Reply $socket 'auth_ok'
        # 1.0.0 sends only auth_ok. Drain the automatic snapshot on newer hosts before list.
        if ($auth.capabilities -contains 'snapshot_pages') { $null = Read-Snapshot $socket }
        return $socket
    } catch {
        $socket.Dispose()
        throw 'Could not authenticate to the local DERMINAL host.'
    } finally { $timeout.Dispose() }
}

function Get-HostSessions($Socket) {
    Send-Message $Socket @{ t = 'list' }
    Read-Snapshot $Socket
}

function Read-SessionDatabase($Path) {
    # Windows includes SQLite. Use OPEN_READONLY (1), not immutable: the host uses WAL.
    if (!('DerminalSessions' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class DerminalSessions {
    const string DLL = "winsqlite3.dll";
    [DllImport(DLL)] static extern int sqlite3_open_v2(byte[] path, out IntPtr db, int flags, IntPtr vfs);
    [DllImport(DLL, CharSet=CharSet.Unicode, ExactSpelling=true)] static extern int sqlite3_prepare16_v2(IntPtr db, string sql, int size, out IntPtr stmt, IntPtr tail);
    [DllImport(DLL)] static extern int sqlite3_step(IntPtr stmt);
    [DllImport(DLL)] static extern IntPtr sqlite3_column_text16(IntPtr stmt, int col);
    [DllImport(DLL)] static extern int sqlite3_finalize(IntPtr stmt);
    [DllImport(DLL)] static extern int sqlite3_close(IntPtr db);
    public static List<string> Read(string path) {
        var rows = new List<string>();
        IntPtr db = IntPtr.Zero, stmt = IntPtr.Zero;
        try {
            if (sqlite3_open_v2(Encoding.UTF8.GetBytes(path + "\0"), out db, 1, IntPtr.Zero) != 0 ||
                sqlite3_prepare16_v2(db, "SELECT metadata FROM sessions", -1, out stmt, IntPtr.Zero) != 0)
                throw new Exception("Cannot open the DERMINAL session database read-only.");
            int rc;
            while ((rc = sqlite3_step(stmt)) == 100)
                rows.Add(Marshal.PtrToStringUni(sqlite3_column_text16(stmt, 0)));
            if (rc != 101) throw new Exception("Incomplete DERMINAL session database read.");
            return rows;
        } finally {
            if (stmt != IntPtr.Zero) sqlite3_finalize(stmt);
            if (db != IntPtr.Zero) sqlite3_close(db);
        }
    }
}
'@
    }
    foreach ($json in [DerminalSessions]::Read($Path)) { $json | ConvertFrom-Json }
}

function Get-LiveSessions($Items) {
    foreach ($item in $Items) {
        if (!$item.sid -or !$item.status) { throw 'Incomplete session metadata.' }
        if ($item.status -in $liveStates) { $item | Select-Object sid, claudeSessionId, cwd, kind, title }
    }
}

function Get-RestoreProblem($Item) {
    $id = [guid]::Empty
    if (![guid]::TryParseExact($Item.claudeSessionId, 'D', [ref]$id) -or $id -eq [guid]::Empty) {
        return 'missing or invalid claudeSessionId'
    }
    if ($Item.cwd.Length -gt 4096 -or ![IO.Directory]::Exists($Item.cwd)) { return 'working directory unavailable' }
}

function Get-DerminalTree {
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $rows = Get-CimInstance Win32_Process -Filter "SessionId = $session" -Property Name, ProcessId, ParentProcessId, CreationDate, ExecutablePath
    $seen = @{}
    # Oldest first: a process cannot be a child of a later owner of its parent's PID.
    foreach ($row in ($rows | Sort-Object CreationDate)) {
        if ($row.Name -notin 'derminal.exe', 'derminal-host.exe', 'derminal-hook.exe' -and !$seen.ContainsKey($row.ParentProcessId)) { continue }
        $seen[$row.ProcessId] = $true
        $p = Get-Process -Id $row.ProcessId -ErrorAction SilentlyContinue
        if (!$p) { continue }
        # Pin the handle before checking identity. CIM truncates fractions of a microsecond.
        $null = $p.Handle
        if ([Math]::Abs(($p.StartTime - $row.CreationDate).Ticks) -ge 10) { throw 'Process identity changed; retry the preview.' }
        [pscustomobject]@{ Name = $row.Name; Id = $p.Id; Parent = $row.ParentProcessId; Path = $row.ExecutablePath; Process = $p }
    }
}

function Format-Processes($Targets) {
    if (!$Targets) { return 'none' }
    ($Targets | Group-Object Name | ForEach-Object { "$($_.Name)($($_.Group.Id -join ','))" }) -join ' '
}

function Get-HostStatus($Exe) {
    try {
        $json = & $Exe --status 2>$null | Out-String
        if ($LASTEXITCODE -eq 0) {
            $status = $json | ConvertFrom-Json
            if ($status.running -eq $true) { return $status }
        }
    } catch { return $null }
}

function Stop-Derminal($Targets, $HostExe, $Forced) {
    $clients = @($Targets | Where-Object Name -eq 'derminal.exe')
    $timer = [Diagnostics.Stopwatch]::StartNew()
    if ('derminal-host.exe' -in $Targets.Name) {
        # The CLI itself can wait 15s. Don't let it extend the chosen grace period.
        $cli = Start-Process -FilePath $HostExe -ArgumentList '--shutdown' -WindowStyle Hidden -PassThru
        $null = $cli.WaitForExit(1000)
    }
    foreach ($client in $clients) {
        if (!$client.Process.HasExited) { $null = $client.Process.CloseMainWindow() }
    }
    while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (!($Targets | Where-Object { !$_.Process.HasExited })) { break }
        Start-Sleep -Milliseconds 200
    }
    $timer.Restart()
    foreach ($target in $Targets) {
        if (!$target.Process.HasExited) {
            Stop-Process -InputObject $target.Process -Force -ErrorAction SilentlyContinue
            if ($?) { $Forced[$target.Id] = $true }
        }
    }
    $retryStopped = $false
    do {
        $remaining = @($Targets | Where-Object { !$_.Process.HasExited })
        if (!$remaining.Count) {
            $remaining = @(Get-DerminalTree)
            if (!$remaining.Count) { return }
            # A tray client can relaunch its host. Never force a PID outside the snapshot.
            $extra = $remaining[0]
            if (!$retryStopped -and $remaining.Count -eq 1 -and $extra.Path -eq $HostExe -and
                $extra.Parent -in $clients.Id -and (Get-HostStatus $HostExe).sessions -eq 0) {
                $null = Start-Process -FilePath $HostExe -ArgumentList '--shutdown' -WindowStyle Hidden -PassThru
                $retryStopped = $true
            }
        }
        Start-Sleep -Milliseconds 200
    } while ($timer.Elapsed.TotalSeconds -lt 10)
    throw "Processes remain after shutdown: $(Format-Processes $remaining)"
}

function Install-Derminal {
    param([string]$Path, [string]$ClientExe)
    $flags = '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', '/NOCLOSEAPPLICATIONS'
    $setup = Start-Process -FilePath $Path -ArgumentList $flags -Wait -PassThru
    if ($setup.ExitCode -ne 0) { throw "Setup failed (exit $($setup.ExitCode))." }
    $hostExe = Join-Path (Split-Path $ClientExe) 'host/derminal-host.exe'
    foreach ($exe in $ClientExe, $hostExe) {
        if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Setup exited 0 but $exe is missing." }
    }
    return $ClientExe, $hostExe
}

function Start-Derminal($ClientExe, $HostExe) {
    # The new app is not a nested CLI session. Keep routing, not the caller's IPC/session identity.
    foreach ($key in 'CLAUDECODE', 'CLAUDE_PID', 'CLAUDE_CODE_SESSION_ID', 'CLAUDE_CODE_CHILD_SESSION',
        'CLAUDE_CODE_CHILD_NOTES_DIR', 'CLAUDE_CODE_MESSAGING_SOCKET', 'CLAUDE_CODE_MESSAGING_TOKEN', 'CLAUDE_CODE_ENTRYPOINT') {
        [Environment]::SetEnvironmentVariable($key, $null, 'Process')
    }
    $client = Start-Process -FilePath $ClientExe -WorkingDirectory (Split-Path $ClientExe) -PassThru
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Milliseconds 500
        if ($client.HasExited) { throw 'Relaunched client exited before host startup.' }
        $status = Get-HostStatus $HostExe
        if ($status) {
            $server = Get-DerminalTree | Where-Object { $_.Path -eq $HostExe -and $_.Parent -eq $client.Id }
            if ($server) { return "$ClientExe (PID $($client.Id)); derminal-host.exe (PID $($server.Id), version $($status.version))" }
        }
    } while ($timer.Elapsed.TotalSeconds -lt 30)
    throw "Host not ready after 30s; client PID $($client.Id)."
}

function Restore-Sessions($Socket, $Sessions, $Failures) {
    $created = @{}
    foreach ($item in $Sessions) {
        if ($Failures.ContainsKey($item.sid)) { continue }
        $id = [guid]::NewGuid().ToString()
        $request = @{ t = 'resume'; id = $id; claudeSessionId = $item.claudeSessionId; cwd = $item.cwd }
        if ($item.title -and $item.title.Length -le 256) { $request.title = $item.title }
        Send-Message $Socket $request
        $reply = Receive-Reply $Socket @('created', 'error') $id
        if ($reply.t -eq 'created') { $created[$item.sid] = $reply.sid }
        else { $Failures[$item.sid] = $reply.reason }
    }
    $live = @(Get-LiveSessions (Get-HostSessions $Socket))
    $count = 0
    foreach ($item in $Sessions) {
        if (!$created.ContainsKey($item.sid)) { continue }
        $newSid = $created[$item.sid]
        if ($newSid -ne $item.sid -and ($live | Where-Object { $_.sid -eq $newSid -and $_.claudeSessionId -eq $item.claudeSessionId })) {
            $count++
        } else { $Failures[$item.sid] = 'not live in verified list' }
    }
    return $count
}

$targets = @(Get-DerminalTree)
$clients = @($targets | Where-Object Name -eq 'derminal.exe')
$servers = @($targets | Where-Object Name -eq 'derminal-host.exe')
$installedClient = Join-Path $env:LOCALAPPDATA 'Programs/DERMINAL/derminal.exe'
$clientExe = if (!$InstallerPath -and $clients.Count) { $clients[0].Path } else { $installedClient }
if (!$clientExe -or !(Test-Path -LiteralPath $clientExe -PathType Leaf)) { throw 'Cannot locate the DERMINAL client to relaunch.' }
$hostExe = Join-Path (Split-Path $clientExe) 'host/derminal-host.exe'
if (!(Test-Path -LiteralPath $hostExe -PathType Leaf)) { throw 'Bundled DERMINAL host is missing.' }
if ($clients.Count -gt 1 -or $servers.Count -gt 1 -or ($servers.Count -and $servers[0].Path -ne $hostExe)) {
    throw 'Multiple or mismatched DERMINAL installations; refusing to switch versions.'
}

$source = 'list'
try {
    if (!$servers.Count) { throw 'No running host.' }
    $socket = Open-Derminal
    try { $items = @(Get-HostSessions $socket) } finally { $socket.Dispose() }
} catch {
    $source = 'read-only SQLite'
    $db = Join-Path $dataDir 'derminal.db'
    if (!$servers.Count -and !(Test-Path -LiteralPath $db)) { $items = @(); $source = 'no host or database' }
    else { $items = @(Read-SessionDatabase $db) }
}
$sessions = @(Get-LiveSessions $items)
$failures = @{}
foreach ($item in $sessions) {
    $problem = Get-RestoreProblem $item
    if ($problem) { $failures[$item.sid] = $problem }
}
$eligible = $sessions.Count - $failures.Count
$ccr = Test-Ccr
$block = $null
if (!$ccr) { $block = 'CCR down' }
elseif ($failures.Count -and !$AcceptUnrestorable) { $block = 'unrestorable sessions' }
elseif ($PID -in $targets.Id) { $block = 'run from outside DERMINAL' }
elseif (Get-NetTCPConnection -State Listen -LocalPort 3456 | Where-Object { $_.OwningProcess -in $targets.Id }) {
    $block = 'CCR listener belongs to the target process tree'
}
if ($DryRun -or $failures.Count -or $block) {
    "Sessions ($source): $($sessions.Count) live, $eligible restorable"
    foreach ($item in $sessions) {
        $detail = if ($failures.ContainsKey($item.sid)) { "unrestorable: $($failures[$item.sid])" } else { 'restorable' }
        "  $($item.sid) [$($item.kind)]: $detail"
    }
    "CCR 127.0.0.1:3456 reachable: $(if ($ccr) { 'yes' } else { 'no' })"
}
if ($DryRun) {
    "Would close: $(Format-Processes $targets)"
    if ($InstallerPath) {
        "Would install: $InstallerPath (silent, no restart)"
        "Would relaunch: $installedClient (on Setup failure: $clientExe)"
    } else { "Would relaunch: $clientExe" }
    if ($block) { "would stop: $block" } else { 'would proceed' }
    exit 0
}
if ($block) {
    "Stopped: $block. Nothing closed."
    if (!$ccr) { exit 3 }
    if ($failures.Count -and !$AcceptUnrestorable) { exit 2 }
    exit 1
}

if ($servers.Count) {
    $before = Get-HostStatus $hostExe
    if ($before -and $before.sessions -ne $sessions.Count) { throw 'Live session count changed. Nothing closed; preview again.' }
}
$null = [IO.Directory]::CreateDirectory($dataDir)
$snapshot = Join-Path $dataDir 'reset-sessions.json'
[IO.File]::WriteAllText($snapshot, (ConvertTo-Json -InputObject $sessions -Depth 3))
$forced = @{}
$installResult = 'not run'
$restarted = 'no'
$restored = 0
$exitCode = 0
try {
    Stop-Derminal $targets $hostExe $forced
    $ccr = Test-Ccr
    if (!$ccr) { $exitCode = 3; throw 'CCR down after shutdown; not relaunching.' }
    if ($InstallerPath) {
        try {
            $clientExe, $hostExe = Install-Derminal $InstallerPath $installedClient
            $installResult = 'succeeded (exit 0)'
        } catch {
            $exitCode = 1
            $installResult = "Failed: $($_.Exception.Message) Falling back to the previous client."
        }
    }
    $restarted = Start-Derminal $clientExe $hostExe
    $socket = Open-Derminal
    try { $restored = Restore-Sessions $socket $sessions $failures } finally { $socket.Dispose() }
    if ($restored -ne $eligible) { $exitCode = 1 }
} catch {
    if (!$exitCode) { $exitCode = 1 }
    "Reset failed: $($_.Exception.Message) Snapshot: $snapshot"
}
'Result:'
"  Closed (graceful): $(Format-Processes ($targets | Where-Object { $_.Process.HasExited -and !$forced.ContainsKey($_.Id) }))"
"  Closed (forced): $(Format-Processes ($targets | Where-Object { $_.Process.HasExited -and $forced.ContainsKey($_.Id) }))"
if ($InstallerPath) { "  Installer: $installResult" }
"  Restarted: $restarted"
"  Sessions restored: $restored/$($sessions.Count)"
foreach ($sid in $failures.Keys) { "    $sid`: $($failures[$sid])" }
"  CCR 127.0.0.1:3456 reachable: $(if ($ccr) { 'yes' } else { 'no' })"
exit $exitCode
