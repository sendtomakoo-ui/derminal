# DERMINAL handoff, 2026-12-22

**Deployed:** Windows and the phone both run 1.3.1+9. Do not use 1.3.0 on Windows. Its terminal ignores typed letters, numbers and symbols.

## What's in 1.3.1

- Typing works in Windows terminals again. 1.3.0 opened its text connection without a view ID, so the Windows engine rejected it.
- Letters typed faster than the app can clear the platform's text no longer repeat.

## What's in 1.3.0

- PowerShell + Claude tracks the conversation, folder, prompts, model and token use. Resuming from a PowerShell session opens a new shell in the conversation's folder.
- Terminal search follows new output and finds text across wrapped lines. Windows keeps scroll positions across tabs and splits. Each device keeps its own text size.
- Android App lock accepts the phone's screen lock or biometrics and requests screenshot protection.
- Sessions can be renamed only in DERMINAL, temporarily or everywhere, including in Claude.
- Choose full or reduced [motion](MOTION.md) on each device, or follow the system setting. Reduced motion skips slides and zooms but keeps some fades.
- Pairing shows the source IP. Session details identify the phone in control. Windows pages through up to 10,000 audit events.

See the [release notes](../releases/CHANGELOG.md), [architecture](ARCHITECTURE.md) and [protocol v1](PROTOCOL.md).

## Verification

**Local release `9d1c7a6` (`release/1.3.1`):**

- Windows: installed in place over 1.3.0+8. The app reported 1.3.1+9. The host and hook reported 1.3.1.0. The window opened and the host responded.
- Android: `adb install -r` succeeded over 1.3.0+8 with DERMINAL in the background. Android reported 1.3.1, version code 9. The installed base APK's SHA-256 matched the release APK.
- Typing: a test build ran the real terminal pane on the Windows engine without a host. Posted key messages arrived once each, in order, at normal speed, in a burst and after the window lost and regained focus.
- `flutter test --concurrency=2` exited 0, 391 passed, 0 failed. `flutter analyze` found no issues.
- `dotnet test tests/Derminal.Host.Tests -c Release` exited 0, 175 passed, 0 failed, 0 skipped.
- `scripts/test-release.ps1` and `scripts/build-release.ps1` both exited 0 for 1.3.1+9. All three packages matched `SHA256SUMS.txt`. The APK verified against the expected release certificate. The Windows installer was unsigned.

**Windows profile: the 4.2 ms target was not met.** At `cc0b96c`, the app ran unfocused without installation, with a fake host, split panes and no renderer instrumentation. A frame missed the target if either build or raster took more than 4.2 ms.

| Output | Median build | Median raster | Over budget (total) | Over budget (panel steps) | Over budget (moving box alone) |
|---|---:|---:|---:|---:|---:|
| Plain | 0.710 ms | 1.953 ms | 83/459 | 37/137 | 20/102 |
| Styled | 1.103 ms | 4.612 ms | 350/470 | 110/145 | 21/104 |

## Local release files

Use the matching set in `releases/`. [Verify the hashes and signatures](../releases/BUILD.md#verify-the-release-files) before updating. The filenames stay the same across builds.

- `DERMINAL-Setup-Windows-x64.exe`
- `DERMINAL-Portable-Windows-x64.zip`
- `DERMINAL-Android.apk` (version 1.3.1, code 9)
- `SHA256SUMS.txt`

### Rollback copies

Earlier packages and manifests under `releases/staging/`:

- `previous-1.3.0+8/` (typing does not work on Windows)
- `previous-1.2.3+7/`
- `previous-1.2.2+6-0087276bc0084d7b9d28b2f97cfff176/`
- `previous-1.2.1+5-117201e23daf4196b340563072168dc4/`
- `previous-1.2.1+4-5b0a3df928524a6798601e293b5e3ca8/`
- `previous-1.2.0-4722bc6365a34e33b6eeac4db69fb6ec/` (1.2.0+3)
- `previous-1.1-before-1.2-32ca506375e24c108554c8942c77bb09/` (recovered 1.1.0+2 with the icon fix and a regenerated manifest)
- `previous-1.1-before-transcript-b117518d9450404aa2ec7506f03ad462/` (before the transcript fix)
- `previous-1.0-fd5b93f052944fc88ab00e1f8e1718b7/` (1.0.0+1)

Do not use the older 1.1 build without the icon fix. Never overwrite a staging folder while its app or host is running.

## Before updating

1. Save work and finish all live terminals. Check the old host with `.\host\derminal-host.exe --status` from the program folder. If it does not respond, do not assume there are zero sessions.
2. With zero live sessions, choose "Stop host" in the tray and confirm, then "Quit app only". Closing the window just hides it. Wait for both processes to exit. Do not force them to quit.
3. Follow the [update instructions](../releases/INSTALL.md). Keep `%LOCALAPPDATA%\DERMINAL` for pairings and session metadata. Install the APK over the existing app. See [remote access](../releases/REMOTE-ACCESS.md) for pairing.

Update Windows and the phone before changing synced themes. Version 1.2.3 can overwrite a device's terminal text size.

Stopping the host loses terminal output. Resuming a saved conversation starts a new process. It does not restore a terminal or attach to an external one.

## Android signing continuity

Back up the original signing key and its configuration together in encrypted offline storage. Keep both out of the repository and packages. Restore missing files before building. A replacement key cannot update the installed app in place. See [Android signing](../packaging/android/SIGNING.md).

Compare the APK signer's public certificate SHA-256 digest with this fingerprint, not the APK file hash or the host TLS fingerprint:

`30:C1:9F:EA:B9:01:DB:2B:CA:0B:37:22:F1:4B:83:BF:F2:08:85:7F:EB:36:88:59:45:90:B1:A4:3A:71:46:28`

## Local build environment

- Flutter 3.50.3: `Z:/DEVTOOLS/flutter/bin/flutter.bat`.
- Android SDK: `Z:/DEVTOOLS/android-sdk`. Compile SDK 37. Check signatures with `build-tools/36.0.0/apksigner.bat`.
- Inno Setup 7.1.1: `Z:/DEVTOOLS/InnoSetup/ISCC.exe`. JDK 21: `C:/Program Files/Java/jdk-21.0.11/bin/keytool.exe`.
- .NET SDK 10.0.301 and Visual Studio Build Tools 2022 with desktop C++ and ATL. Windows Developer Mode supports symbolic links for Flutter plugins.

## Known limits

- The Windows installer is unsigned. SmartScreen can warn.
- Someone already on your tailnet could hold all 64 remote host connections open.
- A paired read-only phone can list saved Claude conversations and see their names across all folders, not just approved ones. The host checks the 128 newest inactive conversation files.
- Tooltips keep their standard fade. Menus can still animate when they open or when you close them with Escape.
- One input can contain up to 64 KiB, including terminal controls. Check the terminal before resending an unconfirmed draft. It may already have arrived.
- The terminal groups adjacent ASCII characters with matching styles when they fit the grid. This does not guarantee 239 Hz.
- DERMINAL blocks a second resume while a slow PowerShell profile loads. It keeps the old card if the launch fails before confirmation. Third-party profiles can behave differently. If PowerShell's constrained language mode blocks the completion signal after a failed resume, you may need to close the new shell before retrying.
- PowerShell + Claude cannot resume in a network folder when `claude` is a `.cmd` or `.bat` file. DERMINAL asks for a local folder instead of failing silently.

## Not tested

- The Windows installer's prompts, and uninstalling.
- Real Claude conversations, including whether an open Claude window picks up a new name before you resume it.
- A real Tailscale connection.
- App behavior on the updated phone, including gestures, the status bar, screen lock, screenshot blocking and frame times.
- The Windows system tray, IME, emoji panel and voice typing.
