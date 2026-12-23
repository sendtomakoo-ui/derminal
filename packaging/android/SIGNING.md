# Android release signing

Release builds use one dedicated key in `%USERPROFILE%\.derminal-signing\derminal-release.jks`. Its credentials are in `%USERPROFILE%\.derminal-signing\key.properties`. Keep both files outside the repository and restrict access to the current Windows user.

`key.properties` contains plaintext secrets. Never commit it, paste its contents into logs, or send it to anyone who does not need signing access.

## Existing releases and updates

The [release build](../../releases/BUILD.md) invokes `Initialize-ReleaseSigning.ps1 -VerifyOnly`. It requires **both original files** and never generates a key. The build checks the reported certificate against the [pinned SHA-256 fingerprint](../../docs/STATUS.md#android-signing-continuity) before packaging, then verifies the APK signature and signer. If files are missing or the fingerprint differs, stop and restore the original pair from backup. Do not change the pin to accept a different key.

The signing helper checks the `derminal` alias and reports the public certificate fingerprint. It looks for `keytool.exe` in `JAVA_HOME`, installed JDKs under `C:\Program Files\Java`, then `PATH`.

Before the APK build, the release script sets `DERMINAL_KEY_PROPERTIES` to the absolute path of `key.properties`. Android Gradle reads the absolute keystore path with forward slashes from `storeFile`. It also requires `storePassword`, `keyPassword`, and `keyAlias`. Release preflight rejects a missing or incomplete configuration instead of using a debug key. Debug builds do not require release signing. Keytool receives the password through an environment variable, not a command-line argument.

## First-time initialization only

Without `-VerifyOnly`, the helper can initialize a new signing identity when neither file exists. If only one exists, it stops. This is not a recovery step for DERMINAL: the existing APK and the build's signer pin require the original key. On a new build PC, restore the original pair rather than initializing another one.

## Backup

Before you distribute an APK, copy both files to an offline encrypted drive or a password manager that supports file attachments. Protect the backup and check that you can restore it. If you lose the signing key, a replacement key alone cannot update existing installations in place.

## Rotation

Do not overwrite or delete the existing key or its backup. Android signing-key rotation with a proof-of-rotation lineage requires both the old and new keys. It also requires a compatible APK signing configuration and tests on the Android versions you support. The release script does not implement rotation. Plan and test the migration before you publish a rotated APK.

A differently signed APK is not an in-place update. Do not uninstall to bypass a signing conflict: uninstalling removes local app data.
