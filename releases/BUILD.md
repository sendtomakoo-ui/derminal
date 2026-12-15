# Release build

Run on Windows x64 with .NET 10 SDK, JDK 21, the Visual Studio C++ desktop build tools required by Flutter Windows, and these tools installed:

- Flutter: `Z:\DEVTOOLS\flutter\bin\flutter.bat`
- Android SDK: `Z:\DEVTOOLS\android-sdk`; APK signing verifier: `build-tools\36.0.0\apksigner.bat`
- Inno Setup compiler: `Z:\DEVTOOLS\InnoSetup\ISCC.exe`
- JDK keytool: `JAVA_HOME\bin\keytool.exe`, an installed JDK under `C:\Program Files\Java`, or PATH. Set `JAVA_HOME` to the JDK if it is not otherwise discoverable by your build tools.

From the repository root in PowerShell 5.1 or later:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-release.ps1
# Optional version override for the Windows installer:
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-release.ps1 -AppVersion 1.0.0
```

The script publishes the self-contained host and hook, builds both Flutter targets, verifies that the APK signer matches the dedicated release certificate and is not an Android debug certificate, compiles the installer, and creates the portable ZIP. Intermediate files go under a unique directory in `releases\staging`. Final files are `DERMINAL-Setup-Windows-x64.exe`, `DERMINAL-Portable-Windows-x64.zip`, `DERMINAL-Android.apk`, and `SHA256SUMS.txt`. The script reports the installer's Authenticode status; `NotSigned` is expected unless a separate signing step is used.

The first build creates an external Android signing key if needed. Back it up before distributing an APK; see [Android signing](../packaging/android/SIGNING.md). The script sets `DERMINAL_KEY_PROPERTIES` to the absolute external `key.properties` path for the Android build. Never copy that file or the keystore into a release.

## Verify artifacts

```powershell
Get-FileHash .\releases\DERMINAL-Setup-Windows-x64.exe, .\releases\DERMINAL-Portable-Windows-x64.zip, .\releases\DERMINAL-Android.apk -Algorithm SHA256
Get-Content .\releases\SHA256SUMS.txt
& 'Z:\DEVTOOLS\android-sdk\build-tools\36.0.0\apksigner.bat' verify --verbose --print-certs .\releases\DERMINAL-Android.apk
if ($LASTEXITCODE -ne 0) { throw 'APK signature verification failed' }
Get-AuthenticodeSignature .\releases\DERMINAL-Setup-Windows-x64.exe
```

Alternatively, from the repository root in Git Bash, verify all three files against the checksum list:

```bash
(cd releases && sha256sum -c SHA256SUMS.txt)
```

Compare each computed hash with the corresponding checksum from a trusted source. Check that the APK signer certificate is the expected release certificate, not `CN=Android Debug`; signature verification alone does not establish that the signer is trusted.
