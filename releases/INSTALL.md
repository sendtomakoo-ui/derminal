# Install DERMINAL

## Windows installer

1. Download `DERMINAL-Setup-Windows-x64.exe` and compare its SHA-256 hash with `SHA256SUMS.txt` from a trusted source. The installer may be unsigned. Before you decide whether to run it, check its Authenticode status and publisher. Windows can show a security warning for an unsigned executable.
2. Run the installer under the Windows account that will use DERMINAL. It installs to `%LOCALAPPDATA%\Programs\DERMINAL` by default. You do not need administrator privileges.
3. Choose a desktop shortcut or **Start DERMINAL host at login** if you want either option. Open DERMINAL from the Start Menu or your desktop shortcut.

To uninstall, open Installed apps in Windows. The uninstaller asks the host to shut down before it removes the program files and optional startup entry. It does not delete `%LOCALAPPDATA%\DERMINAL` or the paired-device information and session metadata in that directory.

## Windows portable

1. Download `DERMINAL-Portable-Windows-x64.zip` and verify its hash.
2. Extract the entire archive to a folder and run `derminal.exe`. Keep the `host` folder and the other extracted files next to the executable.
3. To remove the portable program, stop the host and delete the extracted folder. The separate `%LOCALAPPDATA%\DERMINAL` directory stays on the PC.

## Android APK

1. Download `DERMINAL-Android.apk` and verify its hash against `SHA256SUMS.txt` from a trusted source.
2. Open the APK on the phone. If Android blocks the install, open Android settings and allow **Install unknown apps** for the browser or file manager you used to open the APK. Return to the APK and install it. You can turn that permission off afterward.
3. Open DERMINAL and follow [REMOTE-ACCESS.md](REMOTE-ACCESS.md) to pair the phone with the Windows host.

Install an APK only if you trust its source. Android requires a compatible signing key for future in-place updates.
