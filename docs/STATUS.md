# DERMINAL build status

Coordinator handoff for 2026-12-14. `docs/ARCHITECTURE.md` defines the plan. `docs/PROTOCOL.md` documents the wire fields from the host code.

## Toolchain

The tools are outside PATH. Setup made no global edits.

- Flutter 3.50.3 stable runs from `Z:/DEVTOOLS/flutter/bin/flutter.bat`. The Android SDK at `Z:/DEVTOOLS/android-sdk` includes platforms 35/36/37 and build-tools 35/36.
- Inno Setup 7.1.1 uses `Z:/DEVTOOLS/InnoSetup/ISCC.exe`. The JDK 21 keytool is at `C:/Program Files/Java/jdk-21.0.11/bin/keytool.exe`.
- The build uses the .NET 10.0.301 SDK and Visual Studio Build Tools 2022. The user approved the User Account Control prompt to add the ATL component.
- The user approved turning on Windows Developer Mode for Flutter plugin symlinks.
- The PC runs Tailscale 1.92.5 and is signed in at 100.91.143.117 under the host name fraudkuna. Tailscale lists only the PC. The phone has not joined the network.
- The active GitHub CLI account is sendtomakoo-ui. The repository at https://github.com/sendtomakoo-ui/derminal is private. The push on 2026-12-14 put origin/main at 03a1c86. The old repository Xaii-SR/derminal is empty and unused. Xaii-SR has an unverified email address. The user can delete the old repository.
- `.pok/project.json` configures POK for Z:/DERMINAL. The `/unslop` skill uses `disable-model-invocation`. The user must type `/unslop`.

## Background worker reports

### host-sol

Sol owns `host/`.

**DONE**

The worker finished the first pass. The Release build produced 0 warnings. The worker reported 38/38 xUnit tests passing. Publishing succeeded. The live ConPTY smoke test passed. The worker verified that the DERMINAL hooks merge with user hooks.

**IN PROGRESS**

- The worker is writing loopback secure WebSocket integration tests for pairing, HMAC authentication, rate limiting, revocation, read-only access, `take_control`, deduplication, and `reset`.
- Work continues on `--status` and `--shutdown`.
- The worker is checking hook latency and `"async": true`.
- Protocol additions include remoteAddress, approvedDirs for remote clients, and pair_closed.

### app-sol

Sol owns `apps/derminal` and `assets/`. The Windows release builds at `build/windows/x64/runner/Release/derminal.exe`. The worker verified that closing the window sends the app to the tray. The analyzer reported no issues. The worker reported 12 passing tests.

At the time of this report, the APK built but was DEBUG-signed. The coordinator sent the request to change `build.gradle.kts:8` to read the `DERMINAL_KEY_PROPERTIES` environment variable. The worker still needed to confirm removal of the junction workaround and had not run an integration test against the published host. The worker intentionally omitted the foreground service.

### pack-terra

The worker owns `packaging/`, `scripts/build-release.ps1`, and `releases/*.md`.

**DONE**

The parse checks passed. At the time of this report, the worker had not run ISCC or the full build.

## Signing

The release keystore is `C:/Users/saiah/.derminal-signing/derminal-release.jks`. An access control check confirmed that only the user can access the keystore and `key.properties`. The certificate's SHA-256 fingerprint is `30:C1:9F:EA:B9:01:DB:2B:CA:0B:37:22:F1:4B:83:BF:F2:08:85:7F:EB:36:88:59:45:90:B1:A4:3A:71:46:28`. The user must back up the signing files.

## State at 2026-12-14 23:30

The build produced the files in `releases/`. Their hashes passed verification. The APK signer was CN=DERMINAL. The installer returned NotSigned. The push went to the private repository at github.com/sendtomakoo-ui/derminal. The SHA256SUMS line ending fix for CRLF is complete.

**Open:** Two local clients share the `local` device ID. One client can briefly appear to control a session that the other controls.

**Not tested:**

- Installing and uninstalling DERMINAL with the installer.
- The folder picker and the confirmation before closing an active session.
- Running the app on a phone, using cellular, and taking screenshots at multiple resolutions.
- The Nemotron review.

The user ran /unslop on 2026-12-14. Workers rewrote prose, UI text, and comments in 37 files. Host: format, build, and 41 tests passed. App: format, analyze, and 13 tests passed. Nobody checked the new UI text by hand.

## Coordinator next steps

1. Wait for the host-sol and app-sol reports. Check the apksigner certificate and run the binaries to verify the claims.
2. Run `scripts/build-release.ps1` with `DERMINAL_KEY_PROPERTIES` set. Verify the `releases/` artifacts, SHA256SUMS, and Authenticode status. Expect NotSigned.
3. Run the setup executable, then launch DERMINAL and create a real Claude session. Take screenshots at the required resolutions.
4. Use `reviewer` for an independent Nemotron review of the host security code. The user must type `/unslop` for the pass on interface text and documentation.
5. Sign in to Tailscale on the PC and phone before testing pairing and cellular access. The test needs a physical phone. adb shows no device.
6. Done: the private repository exists and main is pushed.
