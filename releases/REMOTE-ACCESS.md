# Remote access

## Pair an Android phone

1. Connect the Windows computer and phone to the same Tailscale network. Keep the computer awake and the DERMINAL host running. You do not need to forward router ports.
2. On Windows, open "Pair a device" and choose "Show QR code". Keep the QR code private. It contains the host's TLS fingerprint and a single-use pairing code that expires in five minutes.
3. On Android, tap "Scan QR code". Allow camera access and scan the code on the computer screen. On Windows, check which device requested access before you approve it. Choose "Read-only access" if the phone should only show sessions.
4. To let a phone with write access start sessions, open Settings on Windows. Add folders under "Approved remote folders". To resume a conversation, include its original folder. The list limits where sessions start. It does not restrict which files a session can access.

See [Copy and paste in a terminal](INSTALL.md#copy-and-paste-in-a-terminal) for text selection, pasting and read-only limits on the phone.

## Stay connected on Android

"Stay connected" is off by default. It uses more battery to try to keep the current connection open in the background. It cannot keep the computer awake. DERMINAL cannot guarantee delivery if Android stops the app or the network drops.

1. Open and unlock DERMINAL while connected to the paired computer. Open Settings and turn on "Stay connected". Allow notifications and keep the "Stay connected" channel on in Android settings.
2. Android shows a silent, ongoing notification. It shows no terminal text. It does not confirm that the phone can reach the computer. For approval and input alerts, turn on "Session notifications" separately. DERMINAL has no push server.
3. To stop the service, turn off "Stay connected" in DERMINAL settings. You can do this offline. Removing DERMINAL from recent apps stops the service but keeps your preference. To restart the service, reopen and unlock DERMINAL, then reconnect.

The app can retry a lost connection while the service runs. "Biometric lock" hides the workspace and blocks terminal input. It leaves the connection open. DERMINAL turns off "Stay connected" if you forget the host, the host revokes access or the connection is blocked.

## Troubleshooting

### No QR code or connection

Check Tailscale on both devices. Make sure the computer is awake. The host checks the adapter every 15 seconds. Generate a new code if the old one expired or someone used it. A denied request also uses up the code.

### Cannot type

Check whether the device has read-only access. One connection at a time can control a terminal. Choose "Take control" on the device you want to use. If you disconnect before the host confirms your input, check the terminal before you type it again.

### Lost phone

Revoke the phone's access on Windows. The host disconnects the phone and removes its stored secret. To restore access, pair the phone again with a new code.

### Cannot turn on Stay connected

Unlock DERMINAL and connect to the paired computer. Check Android's notification permission for DERMINAL and the "Stay connected" channel. If Android denied access, allow it and turn on "Stay connected" again.

### No session alerts

Turn on "Session notifications" in DERMINAL. Check the "Session updates" channel in Android settings. Approval and input alerts need a live connection.
