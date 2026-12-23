$ErrorActionPreference = 'Stop'

# Use a temporary profile to keep test files separate from the release key.
$helper = Join-Path $PSScriptRoot 'Initialize-ReleaseSigning.ps1'
if (-not (Test-Path -LiteralPath $helper)) {
    throw 'The test cannot create a release key without the signing script.'
}

$originalProfile = $env:USERPROFILE
$testProfile = Join-Path ([IO.Path]::GetTempPath()) ('derminal-signing-test-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $testProfile | Out-Null
try {
    $env:USERPROFILE = $testProfile
    $signingDir = Join-Path $testProfile '.derminal-signing'
    $keystore = Join-Path $signingDir 'derminal-release.jks'
    $properties = Join-Path $signingDir 'key.properties'

    $failed = $false
    try { $null = & $helper -VerifyOnly } catch { $failed = $true }
    if (-not $failed -or (Test-Path -LiteralPath $signingDir)) {
        throw 'Verification must reject an empty profile without creating replacement signing files.'
    }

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
        throw 'The second run changed the keystore or the signing properties.'
    }

    # Inherit from the user-only test directory so an ACL reset would be visible.
    foreach ($path in @($keystore, $properties)) {
        $acl = [IO.File]::GetAccessControl($path, [Security.AccessControl.AccessControlSections]::Access)
        $acl.SetAccessRuleProtection($false, $true)
        [IO.File]::SetAccessControl($path, $acl)
    }
    $verified = @(& $helper -VerifyOnly)
    if (($verified -join "`n") -ne ($output -join "`n") -or
        (Get-FileHash -LiteralPath $keystore -Algorithm SHA256).Hash -ne $keystoreHash -or
        (Get-FileHash -LiteralPath $properties -Algorithm SHA256).Hash -ne $propertiesHash -or
        (Get-Acl -LiteralPath $keystore).AreAccessRulesProtected -or
        (Get-Acl -LiteralPath $properties).AreAccessRulesProtected) {
        throw 'Read-only verification changed the fingerprint, files or permissions.'
    }

    Remove-Item -LiteralPath $properties
    foreach ($verifyOnly in @($true, $false)) {
        $failed = $false
        try { $null = & $helper -VerifyOnly:$verifyOnly } catch { $failed = $true }
        if (-not $failed -or (Test-Path -LiteralPath $properties) -or
            (Get-FileHash -LiteralPath $keystore -Algorithm SHA256).Hash -ne $keystoreHash) {
            throw 'An incomplete signing pair must not be replaced or changed.'
        }
    }
    Write-Output 'Signing checks passed: explicit setup, protected files, read-only verification, empty and incomplete profiles.'
} finally {
    $env:USERPROFILE = $originalProfile
    Remove-Item -LiteralPath $testProfile -Recurse -Force -ErrorAction SilentlyContinue
}
