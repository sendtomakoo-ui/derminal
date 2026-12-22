# xterm 4.0.0 for DERMINAL

The `lib/`, `pubspec.yaml` and MIT `LICENSE` files came from the pub.dev
4.0.0 package (unmodified in 853ce92). The app uses a local path override.
Keep upstream formatting so patches are easy to compare and reapply.

Local changes:

- Reset alternate-screen scrolling when the screen or terminal changes.
- Use terminal-local wheel positions and screen rows for mouse reports;
  encode legacy rows as one-based exactly once.
- Encode Alt+letter as lowercase unless Shift is held.
- Preserve interior blank cells in extracted text, excluding wide glyph fillers.
