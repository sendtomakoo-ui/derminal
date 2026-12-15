param(
    [string] $HostPath = (Join-Path $PSScriptRoot '../src/Derminal.Host/bin/Release/net10.0-windows/win-x64/publish/derminal-host.exe'),
    [string] $HookPublish = (Join-Path $PSScriptRoot '../src/Derminal.Hook/bin/Release/net10.0-windows/win-x64/publish'),
    [switch] $TraceHooks,
    [switch] $ProbeTailnet
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
$hostExe = (Resolve-Path -LiteralPath $HostPath).Path
$hookFiles = (Resolve-Path -LiteralPath $HookPublish).Path
$claudeExe = (Get-Command -Name claude.exe -CommandType Application).Source
$endpoint = Join-Path $env:LOCALAPPDATA 'DERMINAL/host.json'
if (Test-Path -LiteralPath $endpoint) { throw 'An endpoint exists; stop any running DERMINAL host before the smoke test.' }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ("derminal-smoke-" + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $scratch 'bin'
$workspace = Join-Path $scratch 'workspace'
$trace = Join-Path $scratch 'hooks.log'
$null = New-Item -ItemType Directory -Path $stage, $workspace
$process = $null
$socket = $null
$tokenBytes = $null
$received = New-Object 'System.Collections.Generic.List[object]'
$observed = New-Object IO.MemoryStream
$outputCount = 0L

function Send-Frame([hashtable] $Data) {
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Data | ConvertTo-Json -Compress -Depth 4))
    $timer = New-Object Threading.CancellationTokenSource 5000
    try {
        $null = $socket.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text,
            $true, $timer.Token).GetAwaiter().GetResult()
    } finally { $timer.Dispose() }
}

function Read-Frame([int] $Milliseconds) {
    $timer = New-Object Threading.CancellationTokenSource $Milliseconds
    $message = New-Object IO.MemoryStream
    [byte[]] $buffer = New-Object byte[] 16384
    try {
        do {
            $read = $socket.ReceiveAsync([ArraySegment[byte]]::new($buffer), $timer.Token).GetAwaiter().GetResult()
            if ($read.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) {
                throw 'Unexpected WebSocket close.'
            }
            $message.Write($buffer, 0, $read.Count)
        } until ($read.EndOfMessage)
        $bytes = $message.ToArray()
        if ($read.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Binary) {
            if ($bytes.Length -le 25 -or $bytes[0] -ne 1) { throw 'Invalid terminal frame.' }
            $script:outputCount += $bytes.Length - 25
            if ($observed.Length -lt 1048576) { $observed.Write($bytes, 25, $bytes.Length - 25) }
            return
        }
        $frame = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
        $received.Add($frame)
        if ($frame.t -eq 'error' -or $frame.t -eq 'nack' -or $frame.t -eq 'auth_fail') {
            throw "Host rejected smoke command ($($frame.t), $($frame.reason))."
        }
    } finally {
        $message.Dispose()
        $timer.Dispose()
    }
}

function Wait-Frame([scriptblock] $Match, [int] $Seconds = 15) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $Seconds) {
        $found = @($received | Where-Object $Match | Select-Object -Last 1)
        if ($found.Count -ne 0) { return $found[0] }
        Read-Frame ([Math]::Max(100, [int](1000 * ($Seconds - $clock.Elapsed.TotalSeconds))))
    }
    throw 'The test timed out waiting for the expected host response.'
}

function Descendants([int] $ParentPid) {
    $processes = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CreationDate)
    $tree = New-Object 'System.Collections.Generic.HashSet[int]'
    $null = $tree.Add($ParentPid)
    do {
        $before = $tree.Count
        foreach ($candidate in $processes) {
            if ($tree.Contains([int]$candidate.ParentProcessId)) { $null = $tree.Add([int]$candidate.ProcessId) }
        }
    } while ($tree.Count -ne $before)
    return @($processes | Where-Object { $_.ProcessId -ne $ParentPid -and $tree.Contains([int]$_.ProcessId) })
}

try {
    Copy-Item -Path (Join-Path $hookFiles '*') -Destination $stage -Recurse
    Copy-Item -Path (Join-Path (Split-Path $hostExe) '*') -Destination $stage -Recurse -Force
    $stagedHost = Join-Path $stage (Split-Path -Leaf $hostExe)
    $launch = New-Object Diagnostics.ProcessStartInfo
    $launch.FileName = $stagedHost
    $launch.WorkingDirectory = $stage
    $launch.UseShellExecute = $false
    $launch.RedirectStandardOutput = $true
    $launch.RedirectStandardError = $true
    # Remove CLAUDECODE so the host starts as it would from the desktop.
    $launch.EnvironmentVariables.Remove('CLAUDECODE')
    if ($TraceHooks) {
        $shim = Join-Path $scratch 'trace'
        $null = New-Item -ItemType Directory -Path $shim
        # Run the installed CLI with hook tracing. Keep the debug log and hook payloads out of the test output.
        $cmd = "@`"$claudeExe`" --debug hooks --debug-file `"$trace`" %*`r`n"
        [IO.File]::WriteAllText((Join-Path $shim 'claude.cmd'), $cmd, [Text.Encoding]::ASCII)
        $launch.EnvironmentVariables['PATH'] = "$shim;$env:PATH"
    }
    $process = [Diagnostics.Process]::Start($launch)
    $process.BeginOutputReadLine()
    $process.BeginErrorReadLine()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $endpoint) -and $clock.Elapsed.TotalSeconds -lt 12) {
        if ($process.HasExited) { throw "Published host exited during startup ($($process.ExitCode))." }
        Start-Sleep -Milliseconds 50
    }
    $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $rules = (Get-Acl -LiteralPath $endpoint).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
    if ($rules.Count -eq 0 -or @($rules | Where-Object { $_.IdentityReference -ne $userSid }).Count -ne 0) {
        throw 'host.json access rules are not limited to the current user.'
    }
    Write-Output 'Only the current Windows user has an entry in the host.json ACL.'
    $address = Get-Content -LiteralPath $endpoint -Raw | ConvertFrom-Json
    $tokenBytes = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($address.token), $null,
        [Security.Cryptography.DataProtectionScope]::CurrentUser)
    $socket = New-Object Net.WebSockets.ClientWebSocket
    $socket.Options.Proxy = [Net.GlobalProxySelection]::GetEmptyWebProxy()
    $timeout = New-Object Threading.CancellationTokenSource 5000
    try {
        $null = $socket.ConnectAsync([Uri]"ws://127.0.0.1:$($address.port)/v1", $timeout.Token).GetAwaiter().GetResult()
    } finally { $timeout.Dispose() }
    Send-Frame @{t='local_auth'; token=[Text.Encoding]::UTF8.GetString($tokenBytes)}
    $null = Wait-Frame { $_.t -eq 'auth_ok' -and $_.deviceId -eq 'local' }
    Write-Output 'The published host accepted local_auth over loopback.'

    $launchId = [guid]::NewGuid().ToString('D')
    Send-Frame @{t='create'; id=$launchId; cwd=$workspace; title='DERMINAL smoke'}
    $sid = (Wait-Frame { $_.t -eq 'created' -and $_.id -eq $launchId }).sid
    Send-Frame @{t='subscribe'; sid=$sid; from=0}
    $null = Wait-Frame { $_.t -eq 'session_update' -and $_.item.sid -eq $sid -and $_.item.status -eq 'running' } 25
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($outputCount -eq 0 -and $clock.Elapsed.TotalSeconds -lt 8) { Read-Frame 8000 }
    if ($outputCount -eq 0) { throw 'Claude produced no terminal output.' }
    Write-Output "The host reported running after SessionStart. ConPTY returned $outputCount bytes."

    $children = @(Descendants $process.Id | Where-Object { $_.Name -in @('claude.exe','conhost.exe','OpenConsole.exe','cmd.exe') })
    $claudeCount = @($children | Where-Object Name -eq claude.exe).Count
    $consoleCount = @($children | Where-Object Name -in @('conhost.exe','OpenConsole.exe')).Count
    if ($claudeCount -eq 0 -or $consoleCount -eq 0) { throw "The test needs both a Claude process and a console process (claude=$claudeCount, console=$consoleCount)." }

    $inputId = [guid]::NewGuid().ToString('D')
    Send-Frame @{t='input'; sid=$sid; id=$inputId; data=[string][char]3}
    $null = Wait-Frame { $_.t -eq 'ack' -and $_.id -eq $inputId }
    Send-Frame @{t='resize'; sid=$sid; cols=90; rows=28}
    $null = Wait-Frame { $_.t -eq 'session_update' -and $_.item.sid -eq $sid -and $_.item.cols -eq 90 -and $_.item.rows -eq 28 }
    Write-Output 'The host acknowledged Ctrl+C. The terminal now measures 90x28.'

    Send-Frame @{t='close'; sid=$sid; force=$true}
    $null = Wait-Frame { $_.t -eq 'session_removed' -and $_.sid -eq $sid }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $alive = @(foreach ($child in $children) {
            $same = Get-CimInstance Win32_Process -Filter "ProcessId=$($child.ProcessId)"
            if ($same -and $same.CreationDate -eq $child.CreationDate) { $same }
        })
        if ($alive.Count -gt 0) { Start-Sleep -Milliseconds 75 }
    } while ($alive.Count -gt 0 -and $clock.Elapsed.TotalSeconds -lt 8)
    if ($alive.Count -gt 0) { throw "Orphaned terminal descendants: $($alive.Count)." }
    Write-Output "The host removed the session. All tracked processes exited ($claudeCount Claude, $consoleCount console)."

    if ($TraceHooks) {
        $debug = [IO.File]::ReadAllText($trace)
        $existing = Join-Path $env:USERPROFILE '.claude/settings.json'
        $userHooks = @()
        if (Test-Path -LiteralPath $existing) {
            # PowerShell 5's ConvertFrom-Json rejects JSON with case-distinct environment keys.
            Add-Type -AssemblyName System.Web.Extensions
            $json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            try { $userSettings = $json.DeserializeObject([IO.File]::ReadAllText($existing)) }
            catch { throw 'Could not read the configured user hook registrations.' }
            if ($userSettings['hooks'] -and $userSettings['hooks']['SessionStart']) {
                $userHooks = @(foreach ($matcher in $userSettings['hooks']['SessionStart']) {
                    foreach ($hook in $matcher['hooks']) {
                        if ($hook['type'] -eq 'command' -and $hook['command']) { [string]$hook['command'] }
                    }
                })
            }
        }
        $seen = @($userHooks | Where-Object { $debug.Contains($_) }).Count
        $matches = [regex]::Matches($debug, '(?im)^.*\bSessionStart\b.*$')
        $matchedCounts = @($matches | ForEach-Object {
            [regex]::Matches($_.Value, '(?i)\b(\d+)\s+(?:unique\s+|matching\s+|registered\s+)*hooks?\b') |
                ForEach-Object { [int]$_.Groups[1].Value }
        })
        # Print counts and filtered keywords. Never print hook commands, paths, or raw output.
        Write-Output "The trace contains $seen of $($userHooks.Count) configured user hook commands. SessionStart hook counts: $($matchedCounts -join ', ')."
        if ($userHooks.Count -gt 0 -and $seen -eq 0 -and ($matchedCounts | Measure-Object -Maximum).Maximum -lt 2) {
            foreach ($line in $matches) {
                $safeWords = [regex]::Matches($line.Value, '(?i)\b(?:SessionStart|found|matched?|matching|unique|hooks?|commands?|executing|executed|running|registered|configured|startup|userSettings|flagSettings|success|failed|\d{1,2})\b')
                Write-Output ('Diagnostic keywords: ' + ($safeWords.Value -join ' '))
            }
            throw 'The trace did not show whether the CLI kept any user SessionStart hooks.'
        }
        if ($userHooks.Count -gt 0) { Write-Output 'The trace shows a user SessionStart hook alongside the DERMINAL hook from --settings.' }
    }
    if ($ProbeTailnet) {
        [Text.Encoding]::UTF8.GetString($tokenBytes) | & dotnet run --file (Join-Path $PSScriptRoot 'tailnet-smoke.cs') -- ([string]$address.port)
        if ($LASTEXITCODE -ne 0) { throw 'Tailnet protocol smoke failed.' }
    }
    $cli = New-Object Diagnostics.ProcessStartInfo($stagedHost, '--status')
    $cli.UseShellExecute = $false
    $cli.RedirectStandardOutput = $true
    $status = [Diagnostics.Process]::Start($cli)
    try {
        if (-not $status.WaitForExit(10000) -or $status.ExitCode -ne 0) { throw 'Host --status did not succeed.' }
        $result = $status.StandardOutput.ReadToEnd() | ConvertFrom-Json
        if (-not $result.running -or $result.sessions -ne 0) { throw 'Host --status returned unexpected data.' }
    } finally { $status.Dispose() }
    $stop = Start-Process -FilePath $stagedHost -ArgumentList '--shutdown' -PassThru
    try {
        if (-not $stop.WaitForExit(10000) -or $stop.ExitCode -ne 0 -or -not $process.WaitForExit(12000) -or
            $process.ExitCode -ne 0 -or (Test-Path -LiteralPath $endpoint)) {
            throw 'Host --shutdown did not terminate cleanly and remove its endpoint.'
        }
    } finally { $stop.Dispose() }
    Write-Output '--status reported a running host with no sessions. --shutdown stopped the host and removed its endpoint.'
} catch {
    $screen = [Text.Encoding]::UTF8.GetString($observed.ToArray())
    if ($outputCount -gt 0) {
        Write-Output "ConPTY returned $outputCount bytes (trust prompt match=$($screen -match '(?i)trust|safety check'))."
    }
    throw
} finally {
    if ($socket) { $socket.Dispose() }
    if ($process -and -not $process.HasExited) {
        $stop = Start-Process -FilePath $stagedHost -ArgumentList '--shutdown' -PassThru
        if (-not $stop.WaitForExit(10000)) { $stop.Kill() }
        if (-not $process.WaitForExit(12000)) {
            $process.Kill()
            $process.WaitForExit()
            Write-Warning 'The smoke test forced the host to stop during cleanup.'
        }
    }
    if ($process) { $process.Dispose() }
    if ($tokenBytes) { [Array]::Clear($tokenBytes, 0, $tokenBytes.Length) }
    $observed.Dispose()
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
