# Remote access

## Connect and pair

1. Install and run Tailscale on the Windows PC and the Android phone. Sign in to the same account on both devices. Check that both are connected.
2. Start the DERMINAL Windows app and its host. Request a pairing offer on the desktop and display its QR code.
3. Scan the QR code in the DERMINAL Android app. The code expires after five minutes.
4. Approve the phone's request on the desktop. You can grant read-only access. The first pairing attempt uses up the code, even if you deny the request. Request a new code to try again.
5. Keep Tailscale connected while you use the phone. DERMINAL connects to the PC's Tailscale address. You do not need port forwarding.

## Troubleshooting

- If Tailscale is off or disconnected, reconnect it on both devices and try again. The host checks the adapter periodically and has no remote listener while Tailscale is down.
- If the PC is asleep or the host has stopped, wake the PC and start DERMINAL and its host. Reconnect from the phone. Keep the PC awake for remote access.
- If the code expired, someone already used it, or the desktop user denied the request, request a new pairing offer. Approve the new request on the desktop.
- When you revoke a device, the host closes its connections and deletes its stored secret. To restore access, pair the device again with a new QR code.
- If the phone connects but cannot control a session, check whether the phone has read-only access and whether another client controls that session.
