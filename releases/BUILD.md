# Release build

Build on Windows x64. Install the .NET 10 SDK, JDK 21, and the Visual Studio C++ desktop build tools that Flutter requires for Windows. The build uses these tools:

- Flutter runs from `Z:\DEVTOOLS\flutter\bin\flutter.bat`.
- The Android SDK is at `Z:\DEVTOOLS\android-sdk`. Its APK signature verifier is `build-tools\36.0.0\apksigner.bat`.
- The Inno Setup compiler is at `Z:\DEVTOOLS\InnoSetup\ISCC.exe`.
- The build looks for keytool at `JAVA_HOME\bin\keytool.exe`, in an installed JDK under `C:\Program Files\Java`, or on PATH. If the build tools cannot find the JDK, set `JAVA_HOME` to its directory.

Run the build from the repository root in PowerShell 5.1 or later:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-release.ps1
# Optional version override for the Windows installer:
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-release.ps1 -AppVersion 1.0.0
```

The script publishes the self-contained host and hook, then builds both Flutter targets. It checks that the APK signer matches the dedicated release certificate and is not an Android debug certificate. It compiles the installer and creates the portable ZIP. Each build uses a unique directory under `releases\staging` for intermediate files.

The build produces these files:

- `DERMINAL-Setup-Windows-x64.exe`
- `DERMINAL-Portable-Windows-x64.zip`
- `DERMINAL-Android.apk`
- `SHA256SUMS.txt`

The script reports the installer's Authenticode status. Expect `NotSigned` unless you sign the installer in a separate step.

The first build creates an external Android signing key if needed. Follow the [Android signing](../packaging/android/SIGNING.md) instructions to back it up before you distribute an APK. For the Android build, the script sets `DERMINAL_KEY_PROPERTIES` to the absolute path of the external `key.properties` file. Never copy that file or the keystore into a release.

## Verify the release files

```powershell
Get-FileHash .\releases\DERMINAL-Setup-Windows-x64.exe, .\releases\DERMINAL-Portable-Windows-x64.zip, .\releases\DERMINAL-Android.apk -Algorithm SHA256
Get-Content .\releases\SHA256SUMS.txt
& 'Z:\DEVTOOLS\android-sdk\build-tools\36.0.0\apksigner.bat' verify --verbose --print-certs .\releases\DERMINAL-Android.apk
if ($LASTEXITCODE -ne 0) { throw 'APK signature verification failed' }
Get-AuthenticodeSignature .\releases\DERMINAL-Setup-Windows-x64.exe
```

To verify all three files against the checksum list in Git Bash, run this command from the repository root:

```bash
(cd releases && sha256sum -c SHA256SUMS.txt)
```

Compare each computed hash with its checksum from a trusted source. Check that the APK signer's certificate matches the expected release certificate, not `CN=Android Debug`. A valid signature alone does not establish trust in the signer.
