param(
    [ValidatePattern('^[0-9]+\.[0-9]+\.[0-9]+$')]
    [string] $AppVersion
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$releases = Join-Path $root 'releases'
$app = Join-Path $root 'apps/derminal'
$flutter = 'Z:/DEVTOOLS/flutter/bin/flutter.bat'
$iscc = 'Z:/DEVTOOLS/InnoSetup/ISCC.exe'
$androidSdk = 'Z:/DEVTOOLS/android-sdk'
$apksigner = Join-Path $androidSdk 'build-tools/36.0.0/apksigner.bat'
$aapt2 = Join-Path $androidSdk 'build-tools/36.0.0/aapt2.exe'
$icon = Join-Path $app 'windows/runner/resources/app_icon.ico'
$installerScript = Join-Path $root 'packaging/windows/derminal.iss'
$signingScript = Join-Path $root 'packaging/android/Initialize-ReleaseSigning.ps1'
$hostProject = Join-Path $root 'host/src/Derminal.Host/Derminal.Host.csproj'
$hookProject = Join-Path $root 'host/src/Derminal.Hook/Derminal.Hook.csproj'

function Resolve-ReleaseVersion {
    param([string] $Pubspec, [string] $HostVersion, [string] $RequestedVersion)
    $versions = [regex]::Matches($Pubspec, '(?m)^version:[ \t]+([0-9]+\.[0-9]+\.[0-9]+)\+[1-9][0-9]*[ \t]*\r?$')
    if ($versions.Count -ne 1) { throw 'Expected one version: x.y.z+build in pubspec.yaml.' }
    $version = $versions[0].Groups[1].Value
    if ($RequestedVersion -and $RequestedVersion -ne $version) { throw "-AppVersion must match pubspec.yaml ($version)." }
    if ($HostVersion -ne $version) { throw "host/Directory.Build.props must match pubspec.yaml ($version)." }
    return $version
}

function Get-ReleaseFingerprint {
    param([string[]] $SigningReport, [string] $ExpectedFingerprint)
    $match = [regex]::Match(($SigningReport -join "`n"), '(?im)^Release certificate SHA-256:\s*((?:[0-9a-f]{2}:){31}[0-9a-f]{2})\s*$')
    if (-not $match.Success) { throw 'The signing script did not report a valid release certificate fingerprint.' }
    $fingerprint = $match.Groups[1].Value.Replace(':', '')
    if ($fingerprint -ine $ExpectedFingerprint) { throw 'Restore the original Android release key before building an update.' }
    return $fingerprint
}

function Assert-NotificationIcon {
    param([string[]] $Resources, [int] $DumpExitCode)
    if ($DumpExitCode -ne 0) { throw "aapt2 dump resources failed (exit $DumpExitCode)." }
    # The notification plugins resolve this drawable by name, not by its APK file path.
    if (($Resources -join "`n") -cnotmatch '(?m)^[ \t]*resource[ \t]+0x[0-9a-fA-F]{8}[ \t]+drawable/ic_stat_derminal(?:[ \t]|\r?$)') {
        throw 'The APK is missing the compiled notification drawable/ic_stat_derminal.'
    }
}

$pubspec = Get-Content -LiteralPath (Join-Path $app 'pubspec.yaml') -Raw
$hostProps = [xml](Get-Content -LiteralPath (Join-Path $root 'host/Directory.Build.props') -Raw)
$AppVersion = Resolve-ReleaseVersion $pubspec $hostProps.Project.PropertyGroup.Version $AppVersion

foreach ($path in @($flutter, $iscc, $apksigner, $aapt2, $icon, $installerScript, $signingScript, $hostProject, $hookProject)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required release input is missing: $path" }
}
$dotnet = (Get-Command dotnet.exe -ErrorAction Stop).Source

function Invoke-Checked([string] $Program, [string[]] $CommandArguments) {
    & $Program @CommandArguments
    if ($LASTEXITCODE -ne 0) { throw "$Program failed with exit code $LASTEXITCODE." }
}

function Publish-Component([string] $Project, [string] $ExpectedName, [string] $Output) {
    try { $null = [xml](Get-Content -LiteralPath $Project -Raw) }
    catch { throw "Cannot read project XML: $Project" }
    $assemblyName = @(& $dotnet msbuild $Project -nologo '-getProperty:AssemblyName')
    if ($LASTEXITCODE -ne 0 -or $assemblyName.Count -ne 1 -or
        $assemblyName[0] -notmatch '^[A-Za-z0-9_.-]+$') {
        throw "MSBuild did not return a valid AssemblyName for $Project."
    }
    $arguments = @('publish', $Project, '-c', 'Release', '-r', 'win-x64', '--self-contained', 'true', '-o', $Output)
    if ($assemblyName[0] -ine $ExpectedName) { $arguments += "-p:AssemblyName=$ExpectedName" }
    Invoke-Checked $dotnet $arguments
    if (-not (Test-Path -LiteralPath (Join-Path $Output "$ExpectedName.exe") -PathType Leaf)) {
        throw "Publish did not produce $ExpectedName.exe for $Project."
    }
}

# An update must use the original public signing certificate, not just any valid key pair.
$signingReport = @(& $signingScript -VerifyOnly)
$expectedFingerprint = Get-ReleaseFingerprint $signingReport '30C19FEAB901DB2BCA0B3722F14B83BFF208857FEB3688594590B1A43A714628'
$signingReport | Write-Output

$staging = Join-Path (Join-Path $releases 'staging') ([guid]::NewGuid().ToString('N'))
$hostOutput = Join-Path $staging 'host-publish'
$hookOutput = Join-Path $staging 'hook-publish'
$package = Join-Path $staging 'package'
$packageHost = Join-Path $package 'host'
New-Item -ItemType Directory -Force -Path $hostOutput, $hookOutput, $packageHost | Out-Null

Publish-Component $hostProject 'derminal-host' $hostOutput
Publish-Component $hookProject 'derminal-hook' $hookOutput

$oldAndroidHome = $env:ANDROID_HOME
$oldAndroidSdkRoot = $env:ANDROID_SDK_ROOT
$oldProperties = $env:DERMINAL_KEY_PROPERTIES
try {
    $env:ANDROID_HOME = $androidSdk
    $env:ANDROID_SDK_ROOT = $androidSdk
    Push-Location $app
    try {
        Invoke-Checked $flutter @('build', 'windows', '--release')
        $env:DERMINAL_KEY_PROPERTIES = Join-Path $env:USERPROFILE '.derminal-signing/key.properties'
        Invoke-Checked $flutter @('build', 'apk', '--release')
    } finally { Pop-Location }
} finally {
    $env:ANDROID_HOME = $oldAndroidHome
    $env:ANDROID_SDK_ROOT = $oldAndroidSdkRoot
    $env:DERMINAL_KEY_PROPERTIES = $oldProperties
}

$flutterOutput = Join-Path $app 'build/windows/x64/runner/Release'
$apkOutput = Join-Path $app 'build/app/outputs/flutter-apk/app-release.apk'
if (-not (Test-Path -LiteralPath (Join-Path $flutterOutput 'derminal.exe') -PathType Leaf)) {
    throw "Flutter Windows release executable is missing in $flutterOutput."
}
if (-not (Test-Path -LiteralPath $apkOutput -PathType Leaf)) { throw "Flutter release APK is missing: $apkOutput" }
$resourceDump = @(& $aapt2 dump resources $apkOutput)
Assert-NotificationIcon $resourceDump $LASTEXITCODE
Copy-Item -Path (Join-Path $flutterOutput '*') -Destination $package -Recurse -Force
# The host has more dependencies than the hook. Copy the host files last to keep its versions of shared framework files.
Copy-Item -Path (Join-Path $hookOutput '*') -Destination $packageHost -Recurse -Force
Copy-Item -Path (Join-Path $hostOutput '*') -Destination $packageHost -Recurse -Force

$oldPreference = $ErrorActionPreference
try {
    $ErrorActionPreference = 'Continue'
    $apkVerification = @(& $apksigner verify --verbose --print-certs $apkOutput 2>&1)
    $verifyExit = $LASTEXITCODE
} finally { $ErrorActionPreference = $oldPreference }
$verificationText = $apkVerification -join "`n"
if ($verifyExit -ne 0) { throw "APK signature verification failed (exit $verifyExit):`n$verificationText" }
if ($verificationText -notmatch '(?im)^Signer #\d+ certificate DN:\s*') {
    throw 'APK verification did not report a signer certificate.'
}
if ($verificationText -match '(?im)^Signer #\d+ certificate DN:.*\bCN\s*=\s*Android Debug\b') {
    throw 'The APK uses an Android debug certificate. Sign it with the release key.'
}
$signerDigests = [regex]::Matches($verificationText, '(?im)^Signer #\d+ certificate SHA-256 digest:\s*([0-9a-f]{64})\s*$')
if ($signerDigests.Count -eq 0) { throw 'APK verification did not report a signer SHA-256 fingerprint.' }
foreach ($signer in $signerDigests) {
    if ($signer.Groups[1].Value -ine $expectedFingerprint) {
        throw 'APK signer does not match the dedicated release keystore.'
    }
}
Write-Output $verificationText

Invoke-Checked $iscc @("/DAppVersion=$AppVersion", "/DStagingDir=$package", "/O$staging", $installerScript)
$setupPath = Join-Path $staging 'DERMINAL-Setup-Windows-x64.exe'
if (-not (Test-Path -LiteralPath $setupPath -PathType Leaf)) { throw 'Inno Setup did not produce the expected installer.' }

$portableReadme = @'
DERMINAL portable for Windows x64

Extract the whole archive to a folder and run derminal.exe. Keep the host folder beside it.
The host stores paired devices and metadata in %LOCALAPPDATA%\DERMINAL, outside this folder.
Deleting the portable folder does not delete that user data.
'@
[IO.File]::WriteAllText((Join-Path $package 'README-PORTABLE.txt'), $portableReadme, (New-Object Text.UTF8Encoding($false)))
$zipPath = Join-Path $staging 'DERMINAL-Portable-Windows-x64.zip'
Compress-Archive -Path (Join-Path $package '*') -DestinationPath $zipPath
$apkPath = Join-Path $staging 'DERMINAL-Android.apk'
Copy-Item -LiteralPath $apkOutput -Destination $apkPath

$checksums = foreach ($path in @($setupPath, $zipPath, $apkPath)) {
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $([IO.Path]::GetFileName($path))"
}
$checksumPath = Join-Path $staging 'SHA256SUMS.txt'
[IO.File]::WriteAllText($checksumPath, (($checksums -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
$signature = Get-AuthenticodeSignature -LiteralPath $setupPath
Move-Item -LiteralPath $setupPath, $zipPath, $apkPath, $checksumPath -Destination $releases -Force
Write-Output "Installer Authenticode status: $($signature.Status)"
Write-Output "Release files written to $releases"
