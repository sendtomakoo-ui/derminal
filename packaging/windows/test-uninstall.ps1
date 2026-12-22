$ErrorActionPreference = 'Stop'

# Check the uninstall rules without running setup, stopping the host or touching HKCU.
$installer = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'derminal.iss') -Raw
$failures = @()
$guard = [regex]::Match($installer, '(?ims)^function InitializeUninstall\b.*?^end;').Value
if ($installer -match '(?m)^\s*AppMutex\s*=' -or
    $guard -notmatch 'if UninstallSilent then Exit;' -or
    -not $guard.Contains("CheckForMutexes('Local\DERMINAL-Host')") -or
    $guard -notmatch '(?s)Result := MsgBox\(.*live Claude sessions.*MB_YESNO.*= IDYES') {
    $failures += 'Interactive uninstall must warn and allow cancellation when the host is running, without blocking silent upgrades.'
}

$startup = @($installer -split '\r?\n' | Where-Object {
    $_.StartsWith('Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run";') -and
    $_.Contains('ValueName: "DERMINAL Host"')
})
$cleanup = @($startup -notmatch 'Tasks:')
if ($cleanup.Count -ne 1 -or $cleanup[0] -notmatch 'ValueType: none;' -or
    $cleanup[0] -notmatch 'Flags: uninsdeletevalue dontcreatekey\s*$' -or
    -not ($startup -match 'ValueType: string;.*Tasks: starthost')) {
    $failures += 'Uninstall must remove the host Run value independently of the optional startup task, without setting it on install.'
}
if ($failures) { throw ($failures -join "`n") }
Write-Output 'Uninstall script checks passed: live session warning and startup cleanup.'
