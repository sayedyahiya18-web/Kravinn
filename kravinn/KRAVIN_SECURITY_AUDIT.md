# Kravinn security audit

Audit of the system as implemented on 21 August 2026, following the security and
privacy redesign. **Draft for professional review.** No claim of legal
compliance is made anywhere in this document.

Companion documents: `THREAT_MODEL.md`, `KRAVIN_REMAINING_RISKS.md`,
`PRIVACY.md`, `SECURITY.md`, `THIRD_PARTY_NOTICES.md`.

---

## 1. Architecture

Two Flutter apps and a local network link. There is no cloud component.

```
desktop_app/lib/
  security/          security_config · project_sandbox · export_gate
                     audit_log · rate_limiter · telemetry_dto
  services/          pairing_service · project_scanner_service
                     decision_engine · decision_models · agent_memory_service
  screens/           desktop_home_screen (HTTP server lives here)
```

`backend/` is a 40-line stub (`/health` + an echo WebSocket). Neither app calls
it. `frontend/` and `desktop_website/` are React shells with no data layer.

## 2. Data inventory

**Read from the project:** file paths, sizes, mtimes, line counts; imports;
TODO markers; dependency manifests; config files; `.env.example` **key names
only**; git commits, messages, dates, author names, branch.

**Read from the OS (Windows):** whether `code.exe`, `node.exe`, `dart.exe`,
`flutter.exe` are running, with PID and memory. Queried by name — the full
process list is no longer enumerated.

**Never read:** `.env` values, `.ssh`, `.aws`, `.gnupg`, `.kube`, `.netrc`,
anything resolving outside the selected folder.

## 3. Data flows

One path out of the desktop, through `ExportGate`. There is no second path.

## 4. Permissions

Android manifest requests **`CAMERA` only**, for QR pairing. No contacts, SMS,
location, microphone, accessibility services or advertising ID. Desktop requires
no elevation and installs no service or startup entry.

## 5. Network security

| | |
|---|---|
| Listener | `HttpServer.bind(anyIPv4, 8080)` |
| Transport | **plain HTTP — see R-01** |
| CORS | none; wildcard removed |
| Methods | GET and POST only; others 405 |
| Headers | `X-Content-Type-Options`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`, `Server` removed |
| Request cap | 256 KB, refused before reading |
| Response cap | 8 MB, withheld not truncated |
| Rate limit | 120 req/min per IP |

## 6. Authentication

`/pair` verifies the on-screen code — previously it accepted **any** caller. The
code is `Random.secure`, compared in constant time, accepted as a bare PIN,
spaced digits or QR payload. Five wrong attempts lock pairing for five minutes.
Success issues a 256-bit token valid 12 hours. Rotating the code clears sessions.

Every other endpoint requires `X-Kravinn-Token` or `Authorization: Bearer`.

## 7. Authorization

Six endpoints, fixed set: `/pair`, `/project`, `/decisions`,
`/decision/verdict`, `/disconnect`, `/report/download`. No path parameters, no
file-read-by-path, **no execution endpoint**. `allowArbitraryCommands` cannot be
set true — `copyWith` hard-codes it false.

## 8. Encryption

At rest: none — `.kravinn/` is plain JSON inside the project.
In transit: **none. R-01, the largest open gap.**

## 9. Secret protection

Two independent layers:

1. `SecretRedactor` masks credential shapes as evidence is built — AWS, GitHub,
   Stripe, JWT, PEM, URL-embedded credentials, `key = value` forms including
   JSON-quoted keys. The setting **name** survives so evidence stays useful.
2. `DataClassifier` marks `pubspec_raw`, `package`, `env`, `token`, `secret`,
   `password`, `*key*` as SECRET. `ExportGate` drops SECRET **regardless of any
   setting** — verified by a test that enables every permissive flag.

## 10. PII handling

Git author names are treated as personal data. Default is pseudonymisation to a
stable `Contributor NNN`. Controlled by `allowAuthorExport` / `anonymiseAuthors`.

## 11. Git privacy

Commits, messages, dates, hashes and branch export. Remote URLs do **not** — they
can embed credentials. `.git/config` is never read.

## 12. Memory privacy

`allowMemoryExport` defaults **off**. Mobile shows "Memory stays on your
computer" rather than an empty tab. A desktop toggle turns it on.

## 13. AI data handling

No AI or LLM integration exists — verified by inspection. `allowAiExport`
defaults false. Writing agent files into a repository is opt-in, default off,
with a toggle and a plain-language explanation of what gets written.

## 14. Process monitoring

Narrowed from `tasklist /FO CSV` (every process) to one filtered query per
watched image name. PIDs and memory are collected but **excluded from the DTO**.

## 15. Agent control

`/decision/verdict` accepts approve, lock, reject, archive, delete — validated
against that list. Nothing accepts a command string.

## 16. Filesystem sandbox

`ProjectSandbox` resolves every path via `resolveSymbolicLinks` and requires it
to land inside the canonical root. Symlinks refused; UNC and `\\?\` device paths
refused before any filesystem call; credential directories refused inside the
root; prefix collisions (`/app` vs `/app-secrets`) handled by requiring a
separator; depth capped at 24; Windows paths case-folded. **8 tests.**

## 17. Dependency audit

20 direct dependencies, all mainstream. No analytics, advertising, crash
reporting or AI SDK. See `THIRD_PARTY_NOTICES.md`. No SBOM yet — R-07.

## 18. Open-source licences

MIT, BSD, Apache-2.0, ISC and OFL only. No GPL/AGPL/LGPL present.

## 19. Logging

Audit entries carry an event name and a ≤200-char description, never payloads.
In memory only, capped at 500. A test asserts a blocked secret never appears in
the log.

## 20. Crash reporting

None.

## 21. Data retention

`telemetryRetentionDays` exists in policy; **no sweeper enforces it.** R-14.

## 22. Data deletion

Deleting `.kravinn/` removes decisions, memory and recorded decisions. Disconnect
revokes the session. No per-device revoke UI — R-03.

## 23. Incident response

`SECURITY.md` covers reporting and scope. Severity classes and a full IR runbook
are not written. **REQUIRES HUMAN REVIEW**

## 24. Threat model

`THREAT_MODEL.md`, 17 threats with mitigation and residual risk.

## 25–26. Android / iOS compliance

Camera only, justified by QR pairing. Data Safety and App Privacy forms must be
completed from the shipped build. `allowBackup` unreviewed — R-04.

## 27. India / DPDP

Design follows minimisation, purpose limitation, security safeguards and user
control. Whether Kravinn is a Data Fiduciary, Processor or neither — given it
runs wholly on the user's hardware and operates no servers — determines notice,
grievance and breach obligations. **REQUIRES LEGAL REVIEW**

## 28. Remaining risks

`KRAVIN_REMAINING_RISKS.md`. One CRITICAL (R-01, cleartext transport), three
HIGH.

## 29. Recommended lawyer review

DPDP role classification · lawfulness of processing git author names for
non-users · users scanning employer-owned code · store declarations · retention
periods · whether the pseudonymisation used is sufficient for the relevant
regimes.

---

## Test results

`flutter test` — **40 passing**, 1 failing.

The failure is `widget_test.dart`, a RenderFlex overflow in the desktop pairing
card. Verified **pre-existing**: it fails identically on the pre-audit snapshot.
Not introduced by this work, and not fixed by it.

| Suite | Tests |
|---|---|
| `security_test.dart` | 29 — auth, rate limiting, sandbox, export gate, secret scan, audit, policy floor |
| `pairing_test.dart` | 6 |
| `redaction_test.dart` | 4 |
| `leak_test.dart` | 1 — end-to-end DTO leak check |

The leak test measures a real payload: **43,230 → 25,606 bytes (41% smaller)**,
with `pubspec_raw`, `packageConfig`, `fileTree` and absolute paths all absent.
