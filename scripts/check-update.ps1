# Read-only check that the installed app and host match pubspec.yaml. Run it after installing.
$pubspec = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../apps/derminal/pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version: (\d+\.\d+\.\d+)\+') { throw 'Cannot read the version from pubspec.yaml.' }
$expected = $Matches[1]
$install = Join-Path $env:LOCALAPPDATA 'Programs\DERMINAL'
$pin = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar\DERMINAL.lnk'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$exitCode = 0

function Write-Check([bool] $Passed, [string] $Message) {
    if ($Passed) { "PASS $Message" } else {
        "FAIL $Message"
        $script:exitCode = 1
    }
}

function Test-InstalledExe([string] $Path, [string] $Name) {
    if (-not $Path) { return $false }
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return $false }
    return $full.StartsWith("$install\", [StringComparison]::OrdinalIgnoreCase) -and
        [IO.Path]::GetFileName($full) -ieq $Name -and [IO.File]::Exists($full)
}

$target = $null
if (Test-Path -LiteralPath $pin -PathType Leaf) {
    try { $target = (New-Object -ComObject WScript.Shell).CreateShortcut($pin).TargetPath }
    catch { $target = $null }
}
Write-Check (Test-InstalledExe $target 'derminal.exe') "(a) Taskbar: $target"

$command = Get-ItemPropertyValue -LiteralPath $runKey -Name 'DERMINAL Host' -ErrorAction SilentlyContinue
$startup = $null
if ($command -match '^\s*(?:"(?<exe>[^"]+\.exe)"|(?<exe>[^"\s]+\.exe))(?=\s|$)') {
    $startup = [Environment]::ExpandEnvironmentVariables($Matches.exe)
}
Write-Check (Test-InstalledExe $startup 'derminal-host.exe') "(b) Run DERMINAL Host: $startup"

$client = (Get-Item -LiteralPath "$install\derminal.exe" -ErrorAction SilentlyContinue).VersionInfo
$server = (Get-Item -LiteralPath "$install\host\derminal-host.exe" -ErrorAction SilentlyContinue).VersionInfo
$version = "^$([regex]::Escape($expected))(?:[.+-]|`$)"
$updated = $client.FileVersion -match $version -and $client.ProductVersion -match $version -and $server.FileVersion -match $version
Write-Check $updated "(c) Expected ${expected}: client $($client.FileVersion) / $($client.ProductVersion), host $($server.FileVersion)"

$running = Get-Process -Name derminal-host -ErrorAction SilentlyContinue |
    Where-Object { Test-InstalledExe $_.Path 'derminal-host.exe' } | Select-Object -First 1
Write-Check ($null -ne $running) "(d) Running installed derminal-host.exe: $($running.Path)"
exit $exitCode
