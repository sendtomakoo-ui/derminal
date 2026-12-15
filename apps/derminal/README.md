# DERMINAL client

The Windows app connects to the per-user DERMINAL host. The installation directory contains `derminal.exe` and `host/derminal-host.exe`. A Flutter build from source can also start the host from the repository's Release publish directory. Closing the app window leaves the host running. To end live terminals, choose **Stop host and sessions** from the system tray.

Connect the Android phone to the same Tailscale network as the PC. On Windows, open **Pair a phone**. Scan the QR code in the Android app, then approve the phone on the PC. The phone remembers the host. Set the phone's read-only access on Windows.

## Local checks

Use Flutter 3.50.3 and the Android SDK that `android/app/build.gradle.kts` specifies. If the SDK is outside the default location, set `ANDROID_HOME` for the build process.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos --fatal-warnings
flutter test --coverage
flutter build windows --release
flutter build apk --release
```

To sign a release APK, set `DERMINAL_KEY_PROPERTIES` to the absolute path of an external Java properties file. Set `storeFile` to the absolute keystore path. The file must also contain `storePassword`, `keyAlias`, and `keyPassword`. For developer builds, Gradle uses the debug signing key if the variable is unset or the file is missing. Do not commit signing credentials.

See [`docs/ARCHITECTURE.md`](../../docs/ARCHITECTURE.md) for the wire contract. The app includes JetBrains Mono under the [SIL Open Font License](assets/fonts/OFL.txt).
