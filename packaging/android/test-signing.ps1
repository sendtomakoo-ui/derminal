$ErrorActionPreference = 'Stop'

# Use a disposable profile so tests never touch the real release key.
$helper = Join-Path $PSScriptRoot 'Initialize-ReleaseSigning.ps1'
if (-not (Test-Path -LiteralPath $helper)) {
    throw 'Signing helper is missing; a release key cannot be initialized.'
}

$originalProfile = $env:USERPROFILE
$testProfile = Join-Path ([IO.Path]::GetTempPath()) ('derminal-signing-test-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $testProfile | Out-Null
try {
    $env:USERPROFILE = $testProfile
    $signingDir = Join-Path $testProfile '.derminal-signing'
    $keystore = Join-Path $signingDir 'derminal-release.jks'
    $properties = Join-Path $signingDir 'key.properties'

    $output = @(& $helper)
    if (-not (Test-Path -LiteralPath $keystore) -or -not (Test-Path -LiteralPath $properties)) {
        throw 'Signing initialization did not create both files.'
    }
    $settings = ConvertFrom-StringData -StringData (Get-Content -LiteralPath $properties -Raw)
    if ($settings.keyAlias -ne 'derminal' -or $settings.storeFile -ne $keystore.Replace('\', '/')) {
        throw 'Signing properties contain an incorrect alias or keystore path.'
    }
    if (($output -join "`n").Contains($settings.storePassword)) {
        throw 'Signing initialization exposed the password.'
    }
    $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    foreach ($path in @($signingDir, $keystore, $properties)) {
        $acl = Get-Acl -LiteralPath $path
        if (-not $acl.AreAccessRulesProtected) { throw "ACL inheritance is enabled on $path" }
        foreach ($rule in $acl.Access) {
            $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
            if ($sid -ne $userSid) { throw "Unexpected ACL principal on $path" }
        }
    }

    $keystoreHash = (Get-FileHash -LiteralPath $keystore -Algorithm SHA256).Hash
    $propertiesHash = (Get-FileHash -LiteralPath $properties -Algorithm SHA256).Hash
    $null = & $helper
    if ((Get-FileHash -LiteralPath $keystore -Algorithm SHA256).Hash -ne $keystoreHash -or
        (Get-FileHash -LiteralPath $properties -Algorithm SHA256).Hash -ne $propertiesHash) {
        throw 'Re-running signing initialization changed existing key material.'
    }

    Remove-Item -LiteralPath $properties
    $failed = $false
    try { $null = & $helper } catch { $failed = $true }
    if (-not $failed -or (Get-FileHash -LiteralPath $keystore -Algorithm SHA256).Hash -ne $keystoreHash) {
        throw 'An incomplete signing setup must fail without replacing the keystore.'
    }
    Write-Output 'PASS: key creation, permissions, idempotence, and incomplete-setup protection.'
} finally {
    $env:USERPROFILE = $originalProfile
    Remove-Item -LiteralPath $testProfile -Recurse -Force -ErrorAction SilentlyContinue
}
