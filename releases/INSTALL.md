# Install or update DERMINAL

Use a trusted local build. Get `SHA256SUMS.txt` from a trusted source. Compare each file's SHA-256 hash with the matching entry in the list. [Check the installer publisher and APK signing certificate](BUILD.md#verify-the-release-files) before you install. Windows may warn about an unsigned installer.

## Update to 1.3.0

Install 1.3.2 or later. On Windows, typing does not work in 1.3.0, and 1.3.1 needs a click inside the terminal first. Check the [1.3.2+10 build status](../docs/STATUS.md#verification) first. Older packages use the same filenames.

**Update Windows and the phone before changing a synced theme.** Version 1.2.3 can overwrite a device's terminal text size when it receives a theme. With both apps on 1.3.0, each device keeps its own size.

**Save your work first.** Stopping the host ends every live DERMINAL terminal and disconnects all devices. If anyone still needs a session, postpone the upgrade.

1. Finish and exit each live session. Open PowerShell in the old program folder. Run `.\host\derminal-host.exe --status` to check the host version and live session count. If you cannot reach the host, do not assume it has zero sessions.
2. Quit any extra desktop clients. Closing the window hides the app in the tray. "Quit app only" leaves the host running. Once you confirm zero live sessions, right-click the remaining DERMINAL tray icon. Choose "Stop host" and confirm. Then choose "Quit app only". If the host is running without the app, run `.\host\derminal-host.exe --shutdown` in the old program folder instead.
3. Wait for the app and host to exit. If you launched a previous build from `releases\staging`, do not delete or overwrite its folder while either program runs. If files remain locked, cancel the upgrade and check again. Do not force either process to quit or let Setup close a live session.
4. Install in the existing location or extract the portable ZIP into a new folder. Start the new Windows app. Update Android in place with the same signing key. Keep `%LOCALAPPDATA%\DERMINAL` and the phone's app data.

The host keeps pairing and session metadata. It does not keep terminal output. "Resume conversation" opens an available saved conversation in a new terminal. It cannot restore the old process.

On the first upgrade from 1.2.3, DERMINAL checks the most recently active card for each conversation. It keeps that card's name as ["Only in DERMINAL"](#rename-a-session) unless it matches the folder name, the full folder path or, for PowerShell, the Windows profile folder name. This runs once and does not rename anything in Claude.

With the new app running, you can run `.\scripts\check-update.ps1` from the repository root in PowerShell. This read-only check covers the default Windows installation, not the portable copy. It compares the installed versions with `apps/derminal/pubspec.yaml` and checks the taskbar shortcut, startup entry and running host.

## Windows x64

Install Claude Code and sign in under the Windows account you will use for DERMINAL. The host looks for `claude.exe`, `claude.cmd` or `claude.bat` on `PATH` and in `%USERPROFILE%\.local\bin`.

Choose one Windows package:

- For the installer, run `DERMINAL-Setup-Windows-x64.exe` as that user. The default location is `%LOCALAPPDATA%\Programs\DERMINAL`. You can add a desktop shortcut or start the host at sign-in. Open DERMINAL from the Start menu.
- For the portable app, extract all of `DERMINAL-Portable-Windows-x64.zip` into its own folder. Run `derminal.exe`. Keep the `host` folder and other files beside it. Before you move a portable copy, open Settings and turn off "Start host at login". Turn it back on in the new location if needed.

Both packages use the same host data for each Windows user. Before you remove either copy, follow the shutdown steps above. Neither method removes `%LOCALAPPDATA%\DERMINAL`, including device pairings and session metadata.

- For the installed app, use "Installed apps". The 1.3.0 uninstaller warns if the host is running. Continuing ends live sessions. Silent uninstall skips the warning. Uninstall also removes the host's startup entry, even if you enabled it in Settings.
- For the portable app, turn off "Start host at login" before shutdown, then delete the extracted folder.

## Android

1. Verify `DERMINAL-Android.apk` against the [expected signing certificate](../docs/STATUS.md#android-signing-continuity). For an update, install over the existing app. If Android reports a signer conflict, stop and get an APK with the correct signature. Do not uninstall the app to bypass the warning.
2. Open the APK on the phone. If needed, allow "Install unknown apps" for the browser or file manager you used. Turn that permission off after installation.
3. Open DERMINAL. For your first connection, follow the [remote access instructions](REMOTE-ACCESS.md) to pair with the Windows host. The approval prompt shows the phone's IP address as seen by the host. Even a read-only phone can list saved Claude conversations and see their names outside the approved folders.

In Settings, turn on "App lock" to lock DERMINAL when you leave the app. Use your Android screen lock or biometrics to unlock it. Set up a screen lock in Android first. While the setting is on, DERMINAL asks Android to block screenshots, even when the app is unlocked. Locking the app does not disconnect it.

## New sessions

Choose "New session". The first two options let you enter a title and group before you start.

- PowerShell + Claude comes first and is the default. It opens PowerShell in the Windows user's home folder and runs `claude`. Exit Claude to return to the PowerShell prompt. DERMINAL keeps the last conversation ID and folder.
- "Claude in folder…" starts Claude in a folder you choose.
- "Resume conversation…" lets you search saved conversations. Choosing "Resume" under "Saved conversations" starts Claude directly, without PowerShell.

To resume **in PowerShell**, choose "Resume conversation" on the PowerShell session after Claude exits, or "Resume" beside that session under "Disconnected sessions". DERMINAL opens a new PowerShell terminal in the conversation's folder. It leaves the old shell open if it is still running. If `claude` is a `.cmd` or `.bat` file, you cannot resume in a network folder.

DERMINAL blocks a second resume of the same conversation while PowerShell loads your profile. If the launch fails before Claude confirms the resume, the previous card stays in the list. If you interrupt the profile before the resume command starts, you may need to close the new shell before trying again. Third-party profiles can behave differently.

You cannot start a plain terminal. For remote sessions, approve the folder on the Windows computer first. Approve the Windows user's home folder for a new PowerShell + Claude session, or the conversation's original folder to resume it.

If DERMINAL shows "Signed out of Claude", run `claude` at the PowerShell prompt. Enter `/login` in Claude.

## Rename a session

Choose "Rename" in the session's menu, type a name and pick where it applies.

- "Only in DERMINAL" keeps the name until you change it. Claude keeps its own name for the conversation.
- "Temporary" shows the name until the session ends or the host restarts. Then the saved name returns. To bring it back sooner, choose "Use saved name".
- "Everywhere" also renames the conversation in Claude. You see this option only if the session has a Claude conversation. If Claude already has the conversation open, it might show the old name until you resume it.

## Settings

- Open "Appearance" to set "Motion" to "Follow system", "Full" or "Reduced". This setting stays on the device. "Reduced" skips slides and zooms but keeps some fades.
- With both apps on 1.3.0, "Sync theme across devices" leaves terminal text size alone. When you leave the theme or terminal keyboard editor, DERMINAL asks before discarding unsaved edits.
- On Windows, open the audit log in Settings and choose "Load older events" to see earlier entries. The host keeps up to 10,000 events.

<a id="copy-and-paste-in-a-terminal"></a>

## Copy and paste

### Windows

Drag to select text. Hold Shift if the terminal program captures the mouse. Ctrl+C copies selected text. If you have control and select nothing, Ctrl+C sends an interrupt. Ctrl+Shift+C and Ctrl+Insert only copy.

To paste, press Ctrl+V, Ctrl+Shift+V or Shift+Insert. Right-click to choose Copy, Paste, Select all or Clear selection.

### Android

Long-press text to choose Copy, Paste or Select all. You can also tap Paste in the pane header menu or keyboard row.

### Paste limits

Read-only devices can copy. If you paste without control, DERMINAL shows a message instead of sending text. Paste does not add Enter. Line breaks in the text can submit commands. To add Enter, open "Compose text" and choose "Send with Enter".

One input can contain up to 64 KiB of UTF-8 text, including any paste markers and Enter. Send larger selections in smaller pieces.

On Android, reopen "Compose text" in the same session to recover the latest rejected or unconfirmed draft. **Check the terminal before sending an unconfirmed draft again.** The host may have received it before the connection dropped. DERMINAL does not resend it automatically.
