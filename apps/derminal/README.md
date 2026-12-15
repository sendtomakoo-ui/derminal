# DERMINAL client

The Windows interface uses the per-user DERMINAL host. In an installation, `host/derminal-host.exe` is relative to the directory containing `derminal.exe`. A Flutter source-tree build can also launch the host from the repository's Release publish directory. Closing the interface does not stop the host. Use **Stop host and sessions** from the tray when you intend to end live terminals.

On Android, join the same Tailscale network as the PC. Open **Pair a phone** in the Windows interface, scan the QR code in the Android app, and approve the phone on the PC. The phone will remember that host. Read-only access is controlled on Windows.

## Local checks

Use Flutter 3.50.3 and the Android SDK indicated by `android/app/build.gradle.kts`. Set `ANDROID_HOME` for the build process if the SDK is not in the default location.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos --fatal-warnings
flutter test --coverage
flutter build windows --release
flutter build apk --release
```

To sign a release APK, set `DERMINAL_KEY_PROPERTIES` to the absolute path of an external Java properties file with `storeFile` (an absolute keystore path), `storePassword`, `keyAlias`, and `keyPassword`. If the variable is unset or the file is missing, Gradle uses the debug signing key for developer builds. Do not commit signing credentials.

The wire contract lives at [`docs/ARCHITECTURE.md`](../../docs/ARCHITECTURE.md). JetBrains Mono is bundled under the [SIL Open Font License](assets/fonts/OFL.txt).
