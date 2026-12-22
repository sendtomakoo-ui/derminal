# DERMINAL handoff, 2026-12-16

In 1.2.1, the Windows desktop and Android APK share one Flutter app. Both connect to the .NET host on the Windows computer. See the [release notes](../releases/CHANGELOG.md), [installation and upgrades](../releases/INSTALL.md) and [remote access](../releases/REMOTE-ACCESS.md).

## Verification

**1.2.1+5 verification**

**Passed:** The host passed 81/81 tests and Flutter passed 178/178. Dart checked 24 files without changes. Flutter analyze found no issues. All three release hashes matched.

**Verified at runtime:** The host reported 0 sessions. `--shutdown` stopped the host and `CloseMainWindow` closed the client. Silent Setup exited with code 0 without a restart. The Start menu shortcut launched client `1.2.1+5` and host `1.2.1` from `%LOCALAPPDATA%\Programs\DERMINAL`. The first status check could not reach the host. Once it was listening, `--status` returned `{"version":"1.2.1","running":true,"sessions":0}`.

Review fixes 2026-12-16: Passed

The host caches Claude sign-in status for 10 seconds. It still refreshes the status early when you return to PowerShell. The command timeout remains five seconds.

| Status | Checks |
|---|---|
| Tested | Before the fixes, 6 host cases and 1 Flutter case reproduced all four issues. |
| Passed | The Release host suite passed 81/81 tests and skipped 0. Dart checked the format of 24 files and made 0 changes. Flutter analyze found no issues. Flutter passed 178/178 tests. The [release build](../releases/BUILD.md) and all three SHA-256 checks passed. |
| Verified at runtime | The packaged host returned `1.2.1` for `--version`. Windows Terminal ran the active Claude Code process, not DERMINAL. The installed 1.2.0 host reported 0 sessions. The tray command "Quit app only" closed the desktop app. The `--shutdown` command exited with code 0. Both processes exited without force. |
| Verified at runtime | After a second check of the installer hash, silent Setup exited with code 0 without a restart. The installed runner, host and hook matched the staged executables. The Start menu shortcut launched the desktop app and host from `%LOCALAPPDATA%\Programs\DERMINAL`. The `--status` command exited with code 0 and returned `{"version":"1.2.1","running":true,"sessions":0}`. |
| Not tested | The checks did not cover installation on a phone, native biometrics or real Claude sign-in changes. The user installs the APK. The biometric tests used a mock platform channel. |

### 1.2.0+3 verification

| Status | Checks |
|---|---|
| Tested | The earlier run covered the host `dotnet` tests, Flutter formatting, analysis and tests, the Windows release build and the Android debug build. Packaging did not rerun the suite. |
| Passed | The host passed 76/76 tests. Flutter passed 177/177 tests. Formatting, analysis and both builds passed. |
| Passed | The [release build](../releases/BUILD.md) and all three SHA-256 checks passed. The package checks confirmed the Windows versions, ZIP contents, signed APK and notification icon. |
| Verified at runtime | The staged host returned `1.2.0` for `--version` and exited with code 0. At 11:54 local time on 2026-12-16, `--status` reported 2 live sessions on the running `1.0.0` host. |
| Verified at runtime | On 2026-12-16, Setup exited with code 0. The Start menu launched the app and host from `%LOCALAPPDATA%\Programs\DERMINAL`. The `--status` command confirmed that `1.2.0` was running with 0 sessions. |
| Blocked | The `adb devices` command listed no devices. The Android check stopped before installation. |
| Not tested | The checks did not cover the native clipboard, native notifications, the app on a phone or detection of real Claude sign-ins. |

## Local release files

The 1.2.1+5 files in `releases/` match `releases/SHA256SUMS.txt`.

| File | SHA-256 |
|---|---|
| `DERMINAL-Setup-Windows-x64.exe` | `732419c5630eb11e795719f5f544fcc46c6929a068a93776d7d3149c642b43e4` |
| `DERMINAL-Portable-Windows-x64.zip` | `1eb371ea64c523fa37ebacda267be7d7528a6283a8669e139eaf57ffeec26d45` |
| `DERMINAL-Android.apk` | `40dfe4284d0e562b48179a0f5de9d9b346db15b1a539daac2f05d2154b0a10b2` |

### Windows

Authenticode reports "NotSigned" for installer `1.2.1`. The runner version is `1.2.1+5`. The host and hook both use `1.2.1.0`. The SHA-256 hashes of 373/373 files in the ZIP matched `releases/staging/f917c4b62d7e4e41a84fdbb404ad843b/package/`.

### Android

The APK for `com.derminal.app` has version `1.2.1` and version code `5`. It supports `arm64-v8a`, `armeabi-v7a` and `x86_64`. The CRC and v2 signature checks passed. The only signer matched the [original certificate](#android-signing-continuity).

### Rollback copies

- `releases/staging/previous-1.2.1+4-5b0a3df928524a6798601e293b5e3ca8/` contains all three `1.2.1+4` packages and the manifest. Verification passed for 4/4 copies.
- `releases/staging/previous-1.2.0-4722bc6365a34e33b6eeac4db69fb6ec/` contains all three `1.2.0+3` packages and the manifest. Verification passed for 4/4 copies.
- `releases/staging/previous-1.1-before-1.2-32ca506375e24c108554c8942c77bb09/` contains the recovered `1.1.0+2` files and the regenerated manifest. The files matched 3/3 original hashes. Do not use the older build without the icon fix.

## Before updating

- From Claude Code outside DERMINAL, use `/reset -DryRun` to preview or `/reset` to restart the same build and resume live Claude conversations; the reset may force-close remaining processes after the timeout.
- After the 1.2.1 reinstall, both processes ran from `%LOCALAPPDATA%\Programs\DERMINAL`. Check their paths before an upgrade. Do not delete or overwrite a staging folder while either program runs from it.
- Save your work and finish every live terminal. Closing the window hides the app in the tray. "Quit app only" leaves the host running. Once no sessions are live, choose "Stop host" and confirm. Then choose "Quit app only". Do not force either process to quit.
- Keep `%LOCALAPPDATA%\DERMINAL` for pairing and session metadata. Restarting the host ends live terminals and clears the output in memory. Resuming a saved conversation starts a new terminal. It does not restore the old process. DERMINAL cannot attach to live external terminals.
- Older hosts and clients remain compatible. Update both to use all the changes in 1.2.0. The host grants control to a connection, not the shared `local` device identifier. See [architecture](ARCHITECTURE.md) and [protocol v1](PROTOCOL.md).

## Android signing continuity

Keep an encrypted offline backup of `derminal-release.jks` and `key.properties` from `%USERPROFILE%\.derminal-signing\`. Keep both files outside the repository and release packages. If either is missing, stop and restore the original files before you build. A replacement key cannot update the existing app in place. See [Android signing](../packaging/android/SIGNING.md).

Compare the APK signer's certificate with the SHA-256 fingerprint below. Do not use the APK file hash or the host's TLS fingerprint for this check.

`30:C1:9F:EA:B9:01:DB:2B:CA:0B:37:22:F1:4B:83:BF:F2:08:85:7F:EB:36:88:59:45:90:B1:A4:3A:71:46:28`

## Local build environment

- Run Flutter 3.50.3 with `Z:/DEVTOOLS/flutter/bin/flutter.bat`.
- The Android SDK is in `Z:/DEVTOOLS/android-sdk`. Use compile SDK 37 and verify signatures with `build-tools/36.0.0/apksigner.bat`.
- Run Inno Setup 7.1.1 with `Z:/DEVTOOLS/InnoSetup/ISCC.exe`. The JDK 21 key tool is `C:/Program Files/Java/jdk-21.0.11/bin/keytool.exe`.
- The Windows build uses .NET SDK 10.0.301 and Visual Studio Build Tools 2022 with desktop C++ and ATL. Windows Developer Mode supports symbolic links for Flutter plugins.

## Verification for 1.1.0+2

After packaging stage `d90f4a4c5551434699ae524fda1b0c24`, the full Release host and Flutter test suites ran again. Both suites, the analyzer and the format check exited with code 0.

### Passed

- The Release host suite matched the run before packaging: 56 tests passed, 0 failed and 0 skipped. The secure WebSocket tests checked certificate pinning. They did not establish phone or cellular connectivity.
- Before the transcript fix, the host reported `first` instead of `final` for the model. After the fix, 3/3 focused checks passed. Two checks used real temporary ConPTY processes. One ended with a split but complete final JSON entry. The other ended with a truncated entry. The third check confirmed that the host reads the final entry once, at the end of the file.
- The Release test host and bundled host DLLs each matched their own PDB identifier. Both PDBs recorded the current SHA-256 hashes of `ClaudeTranscript.cs` and `SessionManager.cs`.
- Flutter reported 108 passing tests and no skips. The analyzer found no issues. Dart checked the format of 21 files and changed none. The [clipboard](../releases/INSTALL.md#copy-and-paste-in-a-terminal) and [Stay connected](../releases/REMOTE-ACCESS.md#stay-connected-on-android) tests used simulated input, a mock clipboard and a simulated Android service instead of native devices.
- A second APK check found no changes to the signing certificate, icon mapping, application binary interfaces or merged manifest.
- The original signer passed a separate `-VerifyOnly` check. Without a release signing configuration, Android's preflight checks allowed the debug build and rejected the release build as expected.
- The earlier `1.1.0+2` build had the icon fix but not the transcript fix. All four backup files in `releases/staging/previous-1.1-before-transcript-b117518d9450404aa2ec7506f03ad462/` passed verification.
- All three `1.0.0+1` binaries matched `SHA256SUMS.txt`. The SHA-256 hashes of all four copies in `releases/staging/previous-1.0-fd5b93f052944fc88ab00e1f8e1718b7/`, including the manifest, matched the originals.

### Verified at runtime

The isolated Windows app check ran before this packaging stage. It did not run again. The original test's runner, DLL, ICU and Flutter asset files matched the new stage by SHA-256 for 25/25 files. The test used a separate ahead-of-time build. It differed from the shipped build as expected. It kept preferences and the clipboard in memory and used a simulated loopback endpoint.

In a private window, Ctrl+C copied selected text without sending input. The next Ctrl+C sent one interrupt, ETX. Ctrl+V sent multiple lines of Unicode text once without an extra Enter. Right-click copied the selection, then pasted it once.

## Open checks for 1.1.0+2

### Blocked

- `packaging/android/test-signing.ps1` stopped after two failed runs. The first run created a key by mistake in a test profile. The second run confirmed that the script refused an empty profile, but `Set-Acl` required `SeSecurityPrivilege`. The corrected test passed a syntax check but did not run again. It still needs to check how the script handles an incomplete signing pair and whether it preserves existing file permissions.
- Android Debug Bridge listed no devices at the start. Use a phone and an awake Windows computer on the same Tailscale network. Check the APK upgrade, pairing, permissions and reconnection over Wi-Fi and cellular data. Turn [Stay connected](../releases/REMOTE-ACCESS.md#stay-connected-on-android) on and off. Check biometric lock and session alerts.

### Not tested

- The transcript regression checks did not compare the packaged DLLs before and after the fix.
- The isolated Windows check did not cover native key dispatch, the Windows clipboard, the shipped ahead-of-time build, a production host or a launch after installation.
- Windows deployment still needs checks for setup, upgrade, uninstall and launch of the shipped desktop app. Use disposable sessions to check tray shutdown, folder selection, confirmation before closing an active session, simultaneous desktop clients and multiple window sizes.
- To check native Windows keys and the clipboard after a [safe update](#before-updating) to `1.1.0+2`, open a disposable terminal. Select harmless text, press Ctrl+C and paste into Notepad to verify the copy. In Notepad, copy one harmless word without a newline. Press Ctrl+V at an empty terminal prompt. The word should appear once. DERMINAL should not send Enter.
