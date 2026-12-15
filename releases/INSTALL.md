# Install DERMINAL

## Windows installer

1. Download `DERMINAL-Setup-Windows-x64.exe` and compare its SHA-256 hash with `SHA256SUMS.txt` from a trusted source.
2. Run the installer under the Windows account that will use DERMINAL. The default location is `%LOCALAPPDATA%\Programs\DERMINAL`; administrator privileges are not required.
3. Optionally select a desktop shortcut or **Start DERMINAL host at login**. Open DERMINAL from the Start Menu or the selected shortcut.

The setup executable may be unsigned; check its Authenticode status and publisher before deciding whether to run it. Windows may display a security warning for an unsigned executable.

Uninstall through Windows Installed apps. The uninstaller requests host shutdown before removing program files and the optional startup entry. It does **not** delete `%LOCALAPPDATA%\DERMINAL`, including paired-device information and session metadata.

## Windows portable

1. Download `DERMINAL-Portable-Windows-x64.zip` and verify its hash.
2. Extract the entire archive to a folder and run `derminal.exe`. Keep its `host` folder and other extracted files alongside the executable.
3. To remove the portable program, stop the host and delete the extracted folder. `%LOCALAPPDATA%\DERMINAL` remains separately on the PC.

## Android APK

1. Download `DERMINAL-Android.apk` and verify its hash against `SHA256SUMS.txt` from a trusted source.
2. Open the APK on the phone. If Android blocks the install, allow **Install unknown apps** for the browser or file manager opening it in Android settings, then return and install it. You can turn that permission off afterward.
3. Open DERMINAL and pair it with the Windows host as described in [REMOTE-ACCESS.md](REMOTE-ACCESS.md).

Only install an APK from a source you trust. Future in-place updates must be signed with a compatible signing key.
