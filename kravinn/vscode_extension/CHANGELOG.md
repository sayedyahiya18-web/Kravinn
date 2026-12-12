# Changelog

## 0.1.0

First release.

- Serve the open workspace to a paired Kravinn phone over the local network.
- Pairing by QR code or six-digit code, secured with a certificate the phone
  pins. Codes expire; sessions expire; five wrong guesses lock pairing for a
  minute.
- Project view: file counts, lines of code, tech stack, recent changes, and
  git branch, status and history.
- Nothing is written into the workspace. Nothing leaves the two devices.

Not yet served from the extension: Memory, Decisions, Agent Deploy, Progress
and Token Utilization. Those panels report themselves as unavailable rather
than showing empty data.
