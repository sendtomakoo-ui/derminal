param([switch] $VerifyOnly)

$ErrorActionPreference = 'Stop'

$signingDir = Join-Path $env:USERPROFILE '.derminal-signing'
$keystore = Join-Path $signingDir 'derminal-release.jks'
$properties = Join-Path $signingDir 'key.properties'
$userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User

if ($env:JAVA_HOME -and (Test-Path -LiteralPath (Join-Path $env:JAVA_HOME 'bin/keytool.exe'))) {
    $keytool = Join-Path $env:JAVA_HOME 'bin/keytool.exe'
} else {
    $installed = @(Get-ChildItem 'C:/Program Files/Java/*/bin/keytool.exe' -ErrorAction SilentlyContinue |
        Sort-Object { $v = $_.VersionInfo; [version]"$($v.FileMajorPart).$($v.FileMinorPart).$($v.FileBuildPart).$($v.FilePrivatePart)" } -Descending)
    if ($installed.Count -gt 0) {
        $keytool = $installed[0].FullName
    } else {
        $command = Get-Command keytool.exe -ErrorAction SilentlyContinue
        if (-not $command) { throw 'keytool.exe not found. Set JAVA_HOME to a JDK or add its bin directory to PATH.' }
        $keytool = $command.Source
    }
}

function Protect-SigningPath([string] $Path, [bool] $IsDirectory) {
    $section = [Security.AccessControl.AccessControlSections]::Access
    if ($IsDirectory) {
        $acl = [IO.Directory]::GetAccessControl($Path, $section)
        $rule = New-Object Security.AccessControl.FileSystemAccessRule(
            $userSid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
    } else {
        $acl = [IO.File]::GetAccessControl($Path, $section)
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($userSid, 'FullControl', 'Allow')
    }
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($existingRule in @($acl.Access)) { $acl.RemoveAccessRuleSpecific($existingRule) }
    $acl.AddAccessRule($rule)
    if ($IsDirectory) { [IO.Directory]::SetAccessControl($Path, $acl) }
    else { [IO.File]::SetAccessControl($Path, $acl) }
}

$hasKeystore = Test-Path -LiteralPath $keystore -PathType Leaf
$hasProperties = Test-Path -LiteralPath $properties -PathType Leaf
if ($hasKeystore -ne $hasProperties -or ($VerifyOnly -and -not $hasKeystore)) {
    throw 'The original release keystore and key.properties are required. Restore the missing files from backup.'
}
if (-not $VerifyOnly) {
    if (-not (Test-Path -LiteralPath $signingDir -PathType Container)) {
        New-Item -ItemType Directory -Path $signingDir | Out-Null
    }
    Protect-SigningPath $signingDir $true
}

$previousPassword = $env:DERMINAL_SIGNING_STORE_PASSWORD
try {
    if (-not $hasKeystore) {
        $bytes = New-Object byte[] 32
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $env:DERMINAL_SIGNING_STORE_PASSWORD = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        [Array]::Clear($bytes, 0, $bytes.Length)
        $oldPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            & $keytool '-J-Duser.language=en' -genkeypair -alias derminal -keyalg RSA -keysize 4096 `
                -validity 10000 -keystore $keystore -storetype JKS `
                '-storepass:env' DERMINAL_SIGNING_STORE_PASSWORD '-keypass:env' DERMINAL_SIGNING_STORE_PASSWORD `
                -dname 'CN=DERMINAL, O=DERMINAL' -noprompt 2>&1 | Out-Null
            $keytoolExit = $LASTEXITCODE
        } finally { $ErrorActionPreference = $oldPreference }
        if ($keytoolExit -ne 0) { throw 'keytool failed to create the release keystore.' }
        Protect-SigningPath $keystore $false
        $content = @(
            'storeFile=' + $keystore.Replace('\', '/')
            'storePassword=' + $env:DERMINAL_SIGNING_STORE_PASSWORD
            'keyPassword=' + $env:DERMINAL_SIGNING_STORE_PASSWORD
            'keyAlias=derminal'
        ) -join "`n"
        $stream = New-Object IO.FileStream($properties, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
        try {
            $writer = New-Object IO.StreamWriter($stream, (New-Object Text.UTF8Encoding($false)))
            try { $writer.WriteLine($content) } finally { $writer.Dispose() }
        } finally { $stream.Dispose() }
    }
    if (-not $VerifyOnly) {
        Protect-SigningPath $keystore $false
        Protect-SigningPath $properties $false
    }
    try { $settings = ConvertFrom-StringData -StringData (Get-Content -LiteralPath $properties -Raw) }
    catch { throw 'Cannot read the signing properties. Restore key.properties from backup.' }
    if (-not $settings.storeFile -or -not $settings.storePassword -or -not $settings.keyPassword -or
        $settings.keyAlias -ne 'derminal' -or
        [IO.Path]::GetFullPath($settings.storeFile) -ne [IO.Path]::GetFullPath($keystore)) {
        throw 'The signing properties must specify the release keystore path, both passwords, and the derminal alias.'
    }
    $env:DERMINAL_SIGNING_STORE_PASSWORD = $settings.storePassword
    $oldPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $listing = @(& $keytool '-J-Duser.language=en' -list -v -alias derminal -keystore $keystore `
            '-storepass:env' DERMINAL_SIGNING_STORE_PASSWORD 2>&1)
        $keytoolExit = $LASTEXITCODE
    } finally { $ErrorActionPreference = $oldPreference }
    if ($keytoolExit -ne 0) { throw 'keytool could not verify the release keystore and alias.' }
    $fingerprint = ($listing | ForEach-Object { if ("$_" -match 'SHA256:\s*([0-9A-Fa-f:]{95})') { $Matches[1] } } | Select-Object -First 1)
    if (-not $fingerprint) { throw 'keytool did not report a SHA-256 certificate fingerprint.' }
    Write-Output "Release certificate SHA-256: $fingerprint"
} finally {
    $env:DERMINAL_SIGNING_STORE_PASSWORD = $previousPassword
}
