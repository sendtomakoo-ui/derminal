# Changelog

## 1.3.2+10 — local build, 2026-12-22

- On Windows, you can type as soon as a session opens. In 1.3.1, letters were lost until you clicked inside the terminal after starting, resuming or switching sessions.
- Typing also returns to the terminal after you leave the session filter or close a dialog.

## 1.3.1+9 — local build, 2026-12-22

- Fixes typing on Windows. In 1.3.0, the terminal ignored letters, numbers and symbols. Paste and shortcuts still worked.
- Fast typing no longer risks repeating letters on Windows.

## 1.3.0+8 — local build, 2026-12-22

- [PowerShell + Claude](INSTALL.md#new-sessions) now shows when Claude is working, waiting or asking for approval. It tracks the conversation, folder, model and token use. After Claude exits, choose "Resume conversation" on that session to reopen it in a new PowerShell terminal.
- When you [rename a session](INSTALL.md#rename-a-session), choose where the name applies: only in DERMINAL, temporarily until the session ends, or everywhere, including in Claude. On upgrade from 1.2.3, DERMINAL keeps custom names from each conversation's most recent card as "Only in DERMINAL".
- Search finds text across wrapped lines and updates as output arrives. It keeps your selected match and scroll position while the match is still available.
- On Windows, press Ctrl+K, use the arrow keys to choose a command and press Enter. "Save output to file…" now includes the main screen and, if active, the alternate screen.
- On Android, [App lock](INSTALL.md#android) accepts your screen lock or biometrics and asks Android to block screenshots. You can filter disconnected sessions separately from exited ones.
- Each device keeps its own terminal text size when you sync themes. [Update Windows and the phone](INSTALL.md#update-to-130) before changing a synced theme. Version 1.2.3 can overwrite the local size.
- DERMINAL asks before discarding unsaved theme or keyboard changes and before closing any live session.
- Pairing requests show the phone's IP address. Session details name the phone in control. On Windows, choose "Load older events" to see more of the audit log.
- The terminal sits in its own card. On Windows, the terminal waits until a panel finishes sliding before it rewraps the output.
- In Settings, open "Appearance" and set "Motion" to "Follow system", "Full" or "Reduced" on each device. "Reduced" skips slides and zooms but keeps some fades.

### Fixes

- Escape or Enter can dismiss a dialog without waiting for the exit animation, even if you opened it with a click. Menus can still animate when they open or close with Escape. Tooltips keep their standard fade.
- On Windows, typing goes to the remaining terminal as soon as you close the focused split pane. Switching tabs or panes keeps your place in the output. Windows brings the selected tab into view and selects a neighbor when you close it.
- At the top of the terminal history, the search bar moves below a match if there is room. On Android, the search field keeps focus when the terminal keyboard opens or closes.
- DERMINAL blocks a second resume of the same conversation while a slow PowerShell profile loads. If the launch fails before Claude confirms the resume, the old session card stays in the list.
- New terminals no longer inherit a Windows launcher's setting to ignore Ctrl+C. With control and no text selected, Ctrl+C sends an interrupt.
- DERMINAL can draw adjacent ASCII characters together when their styles match and each fits its grid cell. It still draws other text one cell at a time.
- Mouse clicks reach the right row in full-screen programs. Ctrl+A reaches the terminal. Shift+Enter and Alt+Enter send a new line. Windows no longer sends typed text twice when it also receives a hardware key event.
- On Android, "Compose text" restores the latest rejected or unconfirmed draft for that session. [Check the terminal before resending](INSTALL.md#paste-limits). The input may already have arrived.
- Different error messages now appear in turn instead of replacing each other.
- Windows recovers from stale host connection details. The host checks Claude sign-in only while a client is connected.
- A slow terminal no longer forces every other terminal to replay its output. Replay avoids starting in the middle of a UTF-8 character.
- The host checks remote folders before opening them. Timed-out connections no longer count as failed sign-ins. Failed sign-ins and denied pairings can occupy at most 1,000 of the 10,000 audit entries.
- The Windows uninstaller warns before stopping a running host in interactive mode. It removes the host's startup entry even if you enabled it in Settings.

[Protocol v1](../docs/PROTOCOL.md#capabilities-and-initial-state) adds `powershell_resume`, `audit_paging` and `session_names`, plus optional `controllerName` and `savedTitle` in session details and `ip` in pairing requests.

## 1.2.3+7 — local build, 2026-12-18

- The mouse wheel and middle-button autoscroll now work in full-screen apps like Claude Code. DERMINAL scrolls local history when available or forwards the scroll to the app.
- Forwarded wheel events now use codes 64/65 instead of the Shift+wheel codes 68/69.

## 1.2.2+6 — local build, 2026-12-18

- Middle-click to autoscroll on any screen.
- Run `/reset` from Claude Code outside DERMINAL to restart the app and resume live Claude conversations. Use `/reset -DryRun` to preview.

## 1.2.1 local builds, 2026-12-16

- Build 5 rewords app messages.
- PowerShell can start Claude from paths that contain curly apostrophes.
- When you sign in to Claude or sign out, DERMINAL updates your status after about 10 seconds instead of a minute.
- At shutdown, the host clears each terminal's hook token from memory.
- On Android, DERMINAL tells you if your phone lacks biometric hardware. If the phone supports biometrics but you have not set them up, DERMINAL asks you to set up fingerprint or face unlock.

## 1.2.0 local builds, 2026-12-16

Check the [build and install status](../docs/STATUS.md#verification) before [updating](INSTALL.md).

- [New sessions](INSTALL.md#new-sessions) default to PowerShell + Claude. PowerShell opens in the Windows user's home folder and starts Claude. Exit Claude to return to the prompt. You can start Claude in a folder you choose instead. Both options accept a title and group. Use "Resume conversation…" to search saved conversations and reopen one.
- Each session has a badge that shows whether Claude or PowerShell is active. DERMINAL shows your Claude sign-in status on the Windows computer: signed in, signed out or unknown. It also shows whether you use an account or an API key. The host runs `claude auth status` with a 5-second timeout. It caches the result for 60 seconds. The check never reads secrets.
- Choose one of seven theme presets or edit the colors, density, sidebar position, session list style, header style, keyboard row layout and terminal padding. You can import or export themes. The host can sync a theme across devices.
- To [copy and paste](INSTALL.md#copy-and-paste), right-click on Windows to open the menu or long-press on Android to open the toolbar. On Android, you can also tap Paste in the pane header menu or keyboard row.
- On Android, you can search and filter sessions. On Windows, the app restores tabs and split panes for sessions that still exist when you restart it. You can also filter the audit log.
- DERMINAL alerts you when a session finishes, needs attention or exits with an error. You can mute individual sessions. After a ready or waiting alert, DERMINAL waits 10 seconds before it sends either alert again for that session. Approval and exit alerts skip that wait.
- To search terminal output, press Ctrl+Shift+F on Windows or choose "Find in output" on Android. On Windows, you can save the output to a file. DERMINAL shows "The host trimmed earlier output" when the host can no longer replay the full history.

### Fixes

- Android buffers up to 4 KiB of keystrokes while it waits for control. Once it has control, it sends the keystrokes in order. If the host denies control, Android clears input for that session and request alone. Other errors leave the input intact.
- The Android composer keeps your draft and accepts input after biometric unlock. Pairings you forget no longer reappear.
- An interrupted replay no longer erases scrollback. The host sends the full session list before updates and removals. This order prevents an older snapshot from overwriting newer changes.
- The host splits large session lists into pages under 2 MiB to prevent repeated reconnects. If one session exceeds the limit, the host trims the metadata it sends instead of dropping the session. It keeps all the stored metadata.

[Protocol v1](../docs/PROTOCOL.md#capabilities-and-initial-state) adds `powershell_claude`, `session_activity`, `claude_account`, `snapshot_pages`, `theme_sync` and `control_denied`. Older hosts and clients remain compatible. Clients without pagination receive one page. That page can omit sessions at the end of the list.

## 1.1.0+2 — local build, 2026-12-15

Built the Windows x64 installer and portable ZIP and the Android APK locally. Not installed or published externally. The installer is unsigned. The APK signer matched the original release certificate. See [verified files and SHA-256 hashes](../docs/STATUS.md#local-release-files).

- [Copy and paste](INSTALL.md#copy-and-paste-in-a-terminal) in Windows and Android terminals. With a selection, Ctrl+C copies instead of interrupting. Paste sends once, without an extra Enter. Read-only devices can copy.
- Android adds [Stay connected](REMOTE-ACCESS.md#stay-connected-on-android), off by default. It uses a silent ongoing notification to help maintain the existing connection. Session alerts are separate. Background delivery is not guaranteed.
- Terminal control follows the individual connection, including when two windows share one PC. Reconnecting restores output from the last available offset without automatically resending unconfirmed input.
- On exit, the host records the model and token usage from a complete final transcript entry without a trailing newline if its 4 MiB read reaches the end of the file. Live sessions still wait for a newline. Truncated JSON is ignored.
- Desktop shortcuts target the focused pane. Mobile search stays with its session. Pairing and resume actions account for used codes, live conversations and current access rights.
- The [release build](BUILD.md) checks version consistency and the original Android signing certificate. Missing signing files stop release builds instead of creating a replacement key or using debug signing.
- The release script blocks publication if the APK's compiled resource table lacks `drawable/ic_stat_derminal`. Android session alerts and Stay connected look up this icon by name at runtime.

Before [updating from 1.0.0+1](INSTALL.md), save work and finish all live sessions. Stop the old host, then quit the desktop app. Closing the window is not enough.

## 1.0.0+1 — previous local build

- Manage terminal sessions on the Windows host. Keep session metadata, track status through hooks, and discover external and resumable sessions.
- Provide Windows desktop and Android clients. Limit remote access to Tailscale. Pin the TLS certificate and pair devices by QR code. Support device approval, read-only access, and revocation.
- Assign control per session, limit scrollback, and replay output when a client reconnects.
- Offer an optional biometric lock on Android.
- Install DERMINAL per Windows user. Offer a desktop shortcut and host startup at login as installer options.
