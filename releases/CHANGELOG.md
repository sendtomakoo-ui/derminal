# Changelog

## 1.0.0 draft

These notes cover the features in the architecture plan. A feature's inclusion does not confirm that it passed verification. Finalize the notes after verification.

- Manage terminal sessions on the Windows host. Keep session metadata, track status through hooks, and discover external and resumable sessions.
- Provide Windows desktop and Android clients. Limit remote access to Tailscale. Pin the TLS certificate and pair devices by QR code. Support device approval, read-only access, and revocation.
- Assign control per session, limit scrollback, and replay output when a client reconnects.
- Offer an optional biometric lock on Android. The plan also calls for an optional stay-connected foreground service for notifications while the app is connected.
- Install DERMINAL per Windows user. Offer a desktop shortcut and host startup at login as installer options.
