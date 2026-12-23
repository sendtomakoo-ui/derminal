$ErrorActionPreference = 'Stop'

# Load only the installer step. Never run the reset or contact a live host.
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot 'reset-derminal.ps1'), [ref]$null, [ref]$errors)
if ($errors) { throw $errors[0] }
$step = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Install-Derminal'
}, $false)
if (!$step) { throw 'Missing installer step.' }
$install = $step.Body.GetScriptBlock()

$dir = Join-Path $env:TEMP "DERMINAL fixture $([guid]::NewGuid())"
$setup = Join-Path $dir 'fake setup.exe'
$client = Join-Path $dir 'derminal.exe'
$server = Join-Path $dir 'host/derminal-host.exe'
$null = New-Item -ItemType Directory -Path $dir
try {
    Add-Type -OutputAssembly $setup -OutputType WindowsApplication -TypeDefinition @'
using System;
using System.IO;
class FakeSetup {
    static int Main(string[] args) {
        foreach (var flag in new[] { "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART" })
            if (Array.IndexOf(args, flag) < 0) return 99;
        return File.Exists(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "fail")) ? 7 : 0;
    }
}
'@
    $null = New-Item -ItemType File -Path $client, $server -Force
    $result = @(& $install $setup $client)
    if ($result.Count -ne 2 -or $result[0] -ne $client -or $result[1] -ne $server) {
        throw 'Successful Setup did not select the installed client and its host.'
    }
    $null = New-Item -ItemType File -Path (Join-Path $dir 'fail')
    $previousClient, $previousHost = 'old client', 'old host'
    try {
        $previousClient, $previousHost = & $install $setup $client
        throw 'Setup failure was ignored.'
    } catch { if ($_.Exception.Message -notmatch 'exit 7\b') { throw } }
    if ($previousClient -ne 'old client' -or $previousHost -ne 'old host') { throw 'Lost fallback paths.' }
    'Installer fixture passed: installed client and host, exit 7 with previous paths retained.'
} finally { Remove-Item -LiteralPath $dir -Recurse -Force }
