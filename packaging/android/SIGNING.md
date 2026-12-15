# Android release signing

The release build uses one dedicated key in `%USERPROFILE%\.derminal-signing\derminal-release.jks` and its credentials in `%USERPROFILE%\.derminal-signing\key.properties`. Both files are outside the repository and are restricted to the current Windows user. `key.properties` contains plaintext secrets: never commit it, paste its contents into logs, or send it to someone who does not need signing access.

`Initialize-ReleaseSigning.ps1` creates the pair only when neither file exists. If one file is missing, it stops rather than replacing the surviving file. It verifies the `derminal` alias and reports the certificate's public SHA-256 fingerprint. It looks for `keytool.exe` in `JAVA_HOME`, installed JDKs under `C:\Program Files\Java`, then PATH.

The release script sets `DERMINAL_KEY_PROPERTIES` to the absolute path of `key.properties` before building the APK. Android Gradle reads that file's `storeFile` (absolute path with forward slashes), `storePassword`, `keyPassword`, and `keyAlias` values. The password is passed to keytool by environment variable, not in its command line.

## Backup

Before distributing an APK, copy **both files** to an offline encrypted drive or a password manager that supports file attachments. Keep the backup protected and verify it can be restored. If the signing key is lost, a replacement key alone cannot update existing installations in place.

## Rotation

Do not overwrite or delete the existing key or its backup. Android signing-key rotation with a proof-of-rotation lineage requires the old and new keys, compatible APK signing configuration, and testing on the Android versions you support; the release script does not implement rotation. Plan and test that migration before publishing a rotated APK. If the old key is lost or rotation is not supported for a device, installing an APK signed only by a different key requires uninstalling the old app first, which removes that app's local data.
