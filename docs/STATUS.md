# DERMINAL build status (coordinator handoff, 2026-12-14)

Source of truth for the plan: `docs/ARCHITECTURE.md`. Wire fields: `docs/PROTOCOL.md` (written from host code).

## Toolchain (all outside PATH, no global edits)
- Flutter 3.50.3 stable: `Z:/DEVTOOLS/flutter/bin/flutter.bat`; Android SDK `Z:/DEVTOOLS/android-sdk` (platforms 35/36/37, build-tools 35/36).
- Inno Setup 7.1.1: `Z:/DEVTOOLS/InnoSetup/ISCC.exe`. JDK 21 keytool: `C:/Program Files/Java/jdk-21.0.11/bin/keytool.exe`.
- .NET 10.0.301 SDK. VS Build Tools 2022 + ATL component (added, user-approved UAC).
- Windows Developer Mode ON (user-approved) for Flutter plugin symlinks.
- Tailscale 1.92.5 on PC logged in: 100.91.143.117 (host fraudkuna). Phone: not yet on tailnet (status lists only the PC).
- GitHub CLI authed as Xaii-SR (keyring, repo scope). No remote repo created yet; create PRIVATE after first green build.
- POK configured for Z:/DERMINAL (`.pok/project.json`). `/unslop` is disable-model-invocation: user must type it.

## Workers (background agents)
- host-sol (Sol, owns host/): DONE first pass. Release build 0 warnings, 38/38 xUnit pass, publishes OK, live ConPTY smoke passed, hook merge with user hooks verified. IN PROGRESS: loopback WSS integration tests (pairing, HMAC auth, rate limit, revoke, read-only, take_control, dedupe, reset), `--status`/`--shutdown`, hook latency + `"async": true` check, protocol additions (remoteAddress, approvedDirs for remote, pair_closed).
- app-sol (Sol, owns apps/derminal + assets/): Windows release builds (`build/windows/x64/runner/Release/derminal.exe`), close-to-tray verified, analyzer clean, 12 tests pass. APK builds but is DEBUG-signed: must change build.gradle.kts:8 to read `DERMINAL_KEY_PROPERTIES` env var (sent). Also: confirm junction workaround removed; real integration test against published host not yet done. Foreground service intentionally omitted.
- pack-terra (owns packaging/, scripts/build-release.ps1, releases/*.md): DONE. Parse checks pass; ISCC + full build not yet run.

## Signing
- Release keystore `C:/Users/saiah/.derminal-signing/derminal-release.jks` + `key.properties` (user-only ACL, verified). Cert SHA-256 `30:C1:9F:EA:B9:01:DB:2B:CA:0B:37:22:F1:4B:83:BF:F2:08:85:7F:EB:36:88:59:45:90:B1:A4:3A:71:46:28`. User must back it up.

## State at 2026-12-14 23:30
- releases/ built and verified (hashes OK, APK signed CN=DERMINAL, setup NotSigned). Commit on main; private repo github.com/Xaii-SR/derminal created; push blocked: GitHub account email unverified (user must verify at github.com/settings/emails, then `git push -u origin main`).
- Open: SHA256SUMS CRLF fix (pack-terra); shared `local` device id causes brief control misattribution between two local clients; not tested: installer install/uninstall, folder picker, active-session close confirm, phone run, cellular, multi-resolution screenshots, Nemotron review, /unslop.

## Next steps (coordinator)
1. Wait for host-sol + app-sol reports; verify claims (apksigner cert, binaries run).
2. Run `scripts/build-release.ps1` with `DERMINAL_KEY_PROPERTIES` set; verify releases/ artifacts, SHA256SUMS, Authenticode (expected NotSigned).
3. Install via setup exe, launch, create a real Claude session, screenshot at required resolutions.
4. Independent review: `reviewer` (Nemotron) on host security code; `/unslop` pass on UI text + docs (user types it).
5. Once Tailscale logged in on PC + phone: real pairing + cellular test (needs physical phone; adb shows no device).
6. Create private GitHub repo, commit, push.
