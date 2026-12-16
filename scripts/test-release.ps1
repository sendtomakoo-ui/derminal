$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

# Load only the preflight checks, never the commands that build or publish.
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot 'build-release.ps1'), [ref]$null, [ref]$errors)
if ($errors) { throw $errors[0] }
function Get-Check([string] $Name) {
    $check = $ast.Find({ param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name
    }, $false)
    if (-not $check) { throw "Release preflight is missing: $Name" }
    $check.Body.GetScriptBlock()
}
function Assert-Rejected([scriptblock] $Check, [string] $Reason) {
    try { $null = & $Check } catch { return }
    throw "Release preflight accepted $Reason."
}

$pubspec = Get-Content -LiteralPath (Join-Path $root 'apps/derminal/pubspec.yaml') -Raw
$hostProps = [xml](Get-Content -LiteralPath (Join-Path $root 'host/Directory.Build.props') -Raw)
$hostVersion = $hostProps.Project.PropertyGroup.Version
if ($pubspec -notmatch '(?m)^version: (\d+\.\d+\.\d+)\+(\d+)\s*$' -or
    [version]$Matches[1] -le [version]'1.0.0' -or [int]$Matches[2] -le 1) {
    throw 'Both the app version and Android versionCode must advance from 1.0.0+1.'
}
$version = $Matches[1]
$buildNumber = $Matches[2]
$installer = Get-Content -LiteralPath (Join-Path $root 'packaging/windows/derminal.iss') -Raw
$runner = Get-Content -LiteralPath (Join-Path $root 'apps/derminal/windows/runner/Runner.rc') -Raw
if ($installer -notmatch '#define AppVersion "([^"]+)"' -or $Matches[1] -ne $version -or
    $runner -notmatch '#define VERSION_AS_NUMBER ([0-9,]+)' -or $Matches[1].Replace(',', '.') -ne "$version.$buildNumber" -or
    $runner -notmatch '#define VERSION_AS_STRING "([^"]+)"' -or $Matches[1] -ne "$version+$buildNumber") {
    throw 'Windows fallback versions must match the Flutter manifest.'
}

$resolveVersion = Get-Check 'Resolve-ReleaseVersion'
if ((& $resolveVersion $pubspec $hostVersion) -ne $version -or
    (& $resolveVersion 'version: 2.3.4+17' '2.3.4' '2.3.4') -ne '2.3.4') {
    throw 'Installer version was not derived from the Flutter manifest.'
}
Assert-Rejected { & $resolveVersion $pubspec $hostVersion '1.0.0' } 'an installer-only version override'
Assert-Rejected { & $resolveVersion $pubspec '1.0.0' } 'a mismatched host version'
Assert-Rejected { & $resolveVersion 'version: 2.3.4' '2.3.4' } 'a missing Android versionCode'
Assert-Rejected { & $resolveVersion 'version: 2.3.4+0' '2.3.4' } 'versionCode zero'

$checkCertificate = Get-Check 'Get-ReleaseFingerprint'
$report = 'Release certificate SHA-256: ' + (('A1:' * 31) + 'A1')
if ((& $checkCertificate $report ('a1' * 32)) -ne ('A1' * 32)) { throw 'Matching certificate was not recognized.' }
Assert-Rejected { & $checkCertificate $report ('b2' * 32) } 'a replacement certificate'
Assert-Rejected { & $checkCertificate '' ('a1' * 32) } 'a missing certificate'

$checkNotificationIcon = Get-Check 'Assert-NotificationIcon'
$resources = @(
    'Binary APK'
    'Package name=com.derminal.app id=7f'
    '  type drawable id=08 entryCount=1'
    '    resource 0x7f0800ab drawable/ic_stat_derminal'
    '      () (file) res/xa.xml type=XML'
)
& $checkNotificationIcon $resources 0
Assert-Rejected { & $checkNotificationIcon $resources 1 } 'a failed aapt2 dump with partial output'
Assert-Rejected { & $checkNotificationIcon @() 0 } 'an empty resource table'
Assert-Rejected { & $checkNotificationIcon '      () (reference) @drawable/ic_stat_derminal' 0 } 'a reference without a compiled drawable'
foreach ($wrongEntry in @('mipmap/ic_stat_derminal', 'drawable/ic_launcher', 'drawable/ic_stat_derminal_alt', 'drawable/ic_stat_derminal.xml', 'drawable/IC_STAT_DERMINAL')) {
    Assert-Rejected { & $checkNotificationIcon ($resources -replace 'drawable/ic_stat_derminal', $wrongEntry) 0 } $wrongEntry
}
Write-Output "Release checks passed: $version+$buildNumber, version drift, invalid build numbers, certificate mismatch and compiled notification icon."
