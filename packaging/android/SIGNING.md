# Android release signing

Release builds use one dedicated key in `%USERPROFILE%\.derminal-signing\derminal-release.jks`. Its credentials are in `%USERPROFILE%\.derminal-signing\key.properties`. Both files stay outside the repository. Only the current Windows user has access to them.

`key.properties` contains plaintext secrets. Never commit it, paste its contents into logs, or send it to anyone who does not need signing access.

`Initialize-ReleaseSigning.ps1` creates the pair only if neither file exists. If one file is missing, the script stops and leaves the other intact. It verifies the `derminal` alias and reports the certificate's public SHA-256 fingerprint. It looks for `keytool.exe` in this order: `JAVA_HOME`, installed JDKs under `C:\Program Files\Java`, then PATH.

Before the APK build, the release script sets `DERMINAL_KEY_PROPERTIES` to the absolute path of `key.properties`. Android Gradle reads the absolute keystore path with forward slashes from `storeFile`. It also reads `storePassword`, `keyPassword`, and `keyAlias` from that file. Keytool receives the password through an environment variable, not a command-line argument.

## Backup

Before you distribute an APK, copy both files to an offline encrypted drive or a password manager that supports file attachments. Protect the backup and check that you can restore it. If you lose the signing key, a replacement key alone cannot update existing installations in place.

## Rotation

Do not overwrite or delete the existing key or its backup. Android signing-key rotation with a proof-of-rotation lineage requires both the old and new keys. It also requires a compatible APK signing configuration and tests on the Android versions you support. The release script does not implement rotation. Plan and test the migration before you publish a rotated APK.

If you lose the old key or a device does not support rotation, you must uninstall the old app before you can install an APK signed only with a different key. Uninstalling removes the app's local data.
