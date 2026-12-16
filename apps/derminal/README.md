# DERMINAL client

The Windows and Android layouts share one Flutter client. See [installation and upgrades](../../releases/INSTALL.md), [phone pairing](../../releases/REMOTE-ACCESS.md) and the [wire protocol](../../docs/PROTOCOL.md).

Windows connects to the running per-user host first. If needed, the client looks for `host/derminal-host.exe` beside `derminal.exe`. A source build can also look in `host/src/Derminal.Host/bin/Release/net10.0-windows/win-x64/publish/` from the repository root. The host needs `derminal-hook.exe` beside it to start sessions. A Flutter build alone does not package either executable.

Closing the window normally hides it in the tray. **Quit app only** leaves the host running. **Stop host** ends live terminals on all devices; save work and finish the sessions first.

## Local checks

From `apps/derminal` in PowerShell, use the local Flutter 3.50.3 toolchain:

```powershell
$env:ANDROID_HOME = 'Z:\DEVTOOLS\android-sdk'
$env:Path = 'Z:\DEVTOOLS\flutter\bin;' + $env:Path
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos --fatal-warnings
flutter test --coverage
```

Use the [release build](../../releases/BUILD.md) for the packaged Windows client and signed APK. Debug builds do not need the release key. Android release builds require the original signing configuration via `DERMINAL_KEY_PROPERTIES`; Gradle does not fall back to debug signing. Never commit signing files.

For Android's optional background connection, see [Stay connected](../../releases/REMOTE-ACCESS.md#stay-connected-on-android). It is separate from session alerts and off by default.

The client includes JetBrains Mono under the [SIL Open Font License](assets/fonts/OFL.txt).
