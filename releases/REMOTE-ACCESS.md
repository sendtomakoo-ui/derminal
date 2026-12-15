# Remote access

## Connect and pair

1. Install and run Tailscale on the Windows PC and the Android phone. Sign in to the same account on both devices and confirm both are connected.
2. Start the DERMINAL Windows app and its host. On the desktop, request a pairing offer and display its QR code.
3. On the phone, scan the QR code with DERMINAL. The code is single-use and expires after five minutes.
4. Approve the phone's request on the desktop. The approval can make the phone read-only. A code is consumed on the first pairing attempt, even if that request is denied; request a new code to try again.
5. Keep Tailscale connected while using the phone. DERMINAL connects to the PC through its Tailscale address; no port forwarding is needed.

## Troubleshooting

- **Tailscale is off or disconnected:** reconnect it on both devices, then retry. The host does not expose its remote listener while Tailscale is down; it periodically rechecks the adapter.
- **The PC is asleep or the host is stopped:** wake the PC and start DERMINAL and its host, then reconnect from the phone. Remote access requires the PC to remain awake.
- **The code expired, was already used, or was denied:** request a fresh offer and approve the new request on the desktop.
- **A device was revoked:** revocation closes its connections and removes its stored secret. Pair it again with a new QR code if access should be restored.
- **The phone connects but cannot control a session:** check whether it was approved read-only and whether another client currently controls that session.
