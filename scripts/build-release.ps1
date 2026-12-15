param(
    [ValidatePattern('^\d+\.\d+\.\d+(\.\d+)?$')]
    [string] $AppVersion = '1.0.0'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$releases = Join-Path $root 'releases'
$app = Join-Path $root 'apps/derminal'
$flutter = 'Z:/DEVTOOLS/flutter/bin/flutter.bat'
$iscc = 'Z:/DEVTOOLS/InnoSetup/ISCC.exe'
$androidSdk = 'Z:/DEVTOOLS/android-sdk'
$apksigner = Join-Path $androidSdk 'build-tools/36.0.0/apksigner.bat'
$icon = Join-Path $app 'windows/runner/resources/app_icon.ico'
$installerScript = Join-Path $root 'packaging/windows/derminal.iss'
$signingScript = Join-Path $root 'packaging/android/Initialize-ReleaseSigning.ps1'
$hostProject = Join-Path $root 'host/src/Derminal.Host/Derminal.Host.csproj'
$hookProject = Join-Path $root 'host/src/Derminal.Hook/Derminal.Hook.csproj'

foreach ($path in @($flutter, $iscc, $apksigner, $icon, $installerScript, $signingScript, $hostProject, $hookProject)) {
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
        $signingReport = @(& $signingScript)
        $match = [regex]::Match(($signingReport -join "`n"), '(?im)^Release certificate SHA-256:\s*([0-9a-f:]{95})\s*$')
        if (-not $match.Success) { throw 'The signing script did not report a valid release certificate fingerprint.' }
        $expectedFingerprint = $match.Groups[1].Value.Replace(':', '')
        $signingReport | Write-Output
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

Invoke-Checked $iscc @("/DAppVersion=$AppVersion", "/DStagingDir=$package", "/O$releases", $installerScript)
$setupPath = Join-Path $releases 'DERMINAL-Setup-Windows-x64.exe'
if (-not (Test-Path -LiteralPath $setupPath -PathType Leaf)) { throw 'Inno Setup did not produce the expected installer.' }

$portableReadme = @'
DERMINAL portable for Windows x64

Extract the whole archive to a folder and run derminal.exe. Keep the host folder beside it.
The host stores paired devices and metadata in %LOCALAPPDATA%\DERMINAL, outside this folder.
Deleting the portable folder does not delete that user data.
'@
[IO.File]::WriteAllText((Join-Path $package 'README-PORTABLE.txt'), $portableReadme, (New-Object Text.UTF8Encoding($false)))
$zipPath = Join-Path $releases 'DERMINAL-Portable-Windows-x64.zip'
Compress-Archive -Path (Join-Path $package '*') -DestinationPath $zipPath -Force
$apkPath = Join-Path $releases 'DERMINAL-Android.apk'
Copy-Item -LiteralPath $apkOutput -Destination $apkPath -Force

$checksums = foreach ($path in @($setupPath, $zipPath, $apkPath)) {
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $([IO.Path]::GetFileName($path))"
}
[IO.File]::WriteAllText((Join-Path $releases 'SHA256SUMS.txt'), (($checksums -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
$signature = Get-AuthenticodeSignature -LiteralPath $setupPath
Write-Output "Installer Authenticode status: $($signature.Status)"
Write-Output "Release files written to $releases"
