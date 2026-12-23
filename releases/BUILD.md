# Local release build

Build on Windows x64 with the .NET 10 SDK, Visual Studio desktop C++ tools and ATL, JDK 21, Flutter, Android SDK platform 37 and Inno Setup. See [local tool locations](../docs/STATUS.md#local-build-environment). Set `JAVA_HOME` to the JDK directory if needed.

**Before building an update:** back up the original external keystore and `key.properties` together in encrypted offline storage. If either is missing, restore it before continuing. Do not generate a new key for an update. See [Android signing](../packaging/android/SIGNING.md) and the [expected public certificate](../docs/STATUS.md#android-signing-continuity). Never include signing files in the repository or a package.

The release script reads `1.3.2+10` from [pubspec.yaml](../apps/derminal/pubspec.yaml). The Windows installer and host use `1.3.2`. The Android version code is `10`. The script rejects a mismatched [host version](../host/Directory.Build.props) or `-AppVersion` argument. Omit that argument.

Keep the [local copy of xterm 4.0.0](../apps/derminal/third_party/xterm/README.md) in the checkout. Flutter uses it instead of the package from pub.dev.

From `Z:\DERMINAL` in PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-release.ps1
```

The [release script](../scripts/build-release.ps1) calls the signing helper with `-VerifyOnly` before publishing. Missing files or a certificate mismatch stop the build; it does not generate a key. The script publishes the self-contained Windows host and hook, builds both Flutter clients, sets `DERMINAL_KEY_PROPERTIES` for Android and rejects a debug or mismatched APK signer.

Android session alerts and Stay connected look up `ic_stat_derminal` by name at runtime. The script checks the APK's compiled resource table with `aapt2.exe dump resources` (Android SDK Build Tools 36.0.0). It stops before publishing if the check fails or `drawable/ic_stat_derminal` is missing.

Inno Setup, the portable ZIP, the APK and checksums use a unique folder under `releases\staging`. The script moves the four outputs into `releases\` at the end. Never delete a staging folder while its app or host is running. A direct Flutter build is not a substitute for packaging.

Use only the matching set in `releases\` after a successful build. Names are reused across versions:

- `DERMINAL-Setup-Windows-x64.exe`
- `DERMINAL-Portable-Windows-x64.zip`
- `DERMINAL-Android.apk`
- `SHA256SUMS.txt`

## Verify the release files

From the repository root in PowerShell:

```powershell
Get-FileHash .\releases\DERMINAL-Setup-Windows-x64.exe, .\releases\DERMINAL-Portable-Windows-x64.zip, .\releases\DERMINAL-Android.apk -Algorithm SHA256
Get-Content .\releases\SHA256SUMS.txt
& 'Z:\DEVTOOLS\android-sdk\build-tools\36.0.0\apksigner.bat' verify --verbose --print-certs .\releases\DERMINAL-Android.apk
if ($LASTEXITCODE -ne 0) { throw 'APK signature verification failed' }
Get-AuthenticodeSignature .\releases\DERMINAL-Setup-Windows-x64.exe
```

1. Compare all three hashes with a trusted `SHA256SUMS.txt`. In Git Bash, `(cd releases && sha256sum -c SHA256SUMS.txt)` checks the files against the local list.
2. Compare the **signer certificate SHA-256 digest** with the [expected fingerprint](../docs/STATUS.md#android-signing-continuity), ignoring colons and letter case. A valid signature or a matching certificate name alone is not enough. Stop on a mismatch.
3. Inspect the Windows publisher and signature status separately. The build reports Authenticode status but does not sign the installer. `NotSigned` means Windows cannot authenticate its publisher.
