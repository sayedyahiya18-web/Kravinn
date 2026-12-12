# Security policy

## Supported versions

Kravinn is pre-release. Only the current `main` branch receives fixes.

| Version | Supported |
|---|---|
| main | yes |
| earlier builds | no |

## Reporting a vulnerability

Email: **<add a monitored security address before release>**

Please include: what you found, how to reproduce it, what an attacker gains,
and any suggested fix. A proof of concept helps.

We aim to acknowledge within **3 working days** and to give an assessment
within **10 working days**. These are targets, not contractual commitments.

Please do not open a public issue for a security report.

## Scope

In scope: the desktop app, the mobile app, the local pairing protocol, the
scanner, and the export gate.

Out of scope: attacks that assume the desktop OS account is already
compromised; physical access to an unlocked machine; social engineering; denial
of service against the user's own machine.

## Testing rules

- Test only against your own installation and your own projects.
- Do not test against anyone else's machine or network.
- Do not access, modify or retain data belonging to other people.
- Do not run automated scanners against systems you do not own.

## Known limitations

These are documented rather than hidden. See `KRAVIN_REMAINING_RISKS.md`.

- Transport between desktop and mobile is **plain HTTP on the local network**.
- Pairing codes and session tokens are held in ordinary storage, not the
  platform keystore.

Both are tracked as blockers for a public release.
