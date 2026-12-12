# Kravinn — remaining risks

Everything still open after the security work of 21 August 2026. Nothing here
is hidden or softened. Items marked **REQUIRES HUMAN / LEGAL REVIEW** are ones I
could not settle from the codebase alone.

---

## CRITICAL

### R-01 Transport is unencrypted
Desktop and mobile talk over plain HTTP on the LAN. Anyone able to observe the
network sees all exported telemetry **and the session token**, and can replay
that token until it expires.

Authentication was added, but authentication over cleartext protects against a
passive stranger, not against someone on the wire.

*Fix:* TLS with a self-signed certificate generated per install, pinned into the
mobile app during pairing. Or a Noise/libsodium channel keyed by the pairing
code. The QR payload should carry the certificate fingerprint.

*Blocker for public release.* Section 4 of the brief is **not** satisfied.

---

## HIGH

### R-02 Secrets are not in platform secure storage
Pairing codes and session tokens live in process memory on the desktop and in
ordinary app storage on mobile. A device backup or another app with storage
access could recover a token.

*Fix:* `flutter_secure_storage` on mobile (Keychain / Keystore), DPAPI or
Credential Manager on Windows. Requires a new dependency.

Section 17 is **not** satisfied.

### R-03 No device identity or device management
Sessions are anonymous bearer tokens. There is no per-device credential, no list
of connected devices, no per-device revoke — only "revoke all" via code
rotation or disconnect.

Sections 3 (device-specific credentials) and 25 are **partially** satisfied.

### R-04 Android backup may capture app data
`allowBackup` has not been reviewed. Session tokens and cached telemetry could
be included in a cloud backup.

*Fix:* set `android:allowBackup="false"` or supply backup rules excluding
Kravinn data. Section 47 is **not** satisfied.

---

## MEDIUM

### R-05 Secret detection is pattern-based
Detection covers AWS, GitHub, Stripe, JWT, PEM, URL-embedded credentials and
`key = value` forms. A novel or bespoke credential format could pass. It is a
mitigation, not a guarantee.

### R-06 Agent sharing hands data to tools we do not control
When enabled, decisions are written where Claude Code, Cursor and Gemini read
them. What those tools do next is governed by their terms. Disclosed in
`PRIVACY.md`; cannot be enforced technically.

### R-07 No SBOM or dependency vulnerability scanning
Licences are documented; known-CVE scanning is not wired into the build.
*Fix:* `osv-scanner` or `npm audit` + `dart pub outdated` in CI. Section 20 is
**partially** satisfied.

### R-08 Test execution controls are unbuilt
Section 15 describes an approval flow for running project commands. Kravinn
currently **never executes project scripts**, so there is nothing unsafe today —
but there is also no approval UI. If a test runner is added, that flow must be
built first.

### R-09 The pairing code is visible on screen
Anyone who can see the desktop display can pair. Inherent to the design.

### R-10 Rate limiting is per-IP and in memory
An attacker changing source IP resets their budget. Bounded by the 5-attempt
pairing lockout, which is not IP-scoped.

---

## LOW

### R-11 `debugPrint` calls are not centrally audited
The audit log is disciplined about payloads. Ordinary debug logging elsewhere
has not been swept line by line.

### R-12 Symlink escape test self-skips without privilege
Windows needs elevation to create symlinks, so that one test returns early on
an unprivileged run. The absolute-path and UNC cases still cover the boundary.

### R-13 No release/debug separation
Sections 50–51 ask for verified separation of debug and production builds.
Not yet configured.

---

## Requires human / legal review

- **DPDP role.** Whether Kravinn is a Data Fiduciary, a Data Processor, or
  neither, given it runs entirely on the user's hardware and operates no
  servers. Everything downstream — notice, grievance officer, breach duties —
  depends on the answer. **REQUIRES LEGAL REVIEW**
- **Git author names.** Treated as personal data and pseudonymised by default.
  Whether that satisfies GDPR/DPDP for data about non-users is a lawyer's call.
  **REQUIRES LEGAL REVIEW**
- **Employer-owned code.** Whether users may point Kravinn at work
  repositories is governed by their own contracts. **REQUIRES LEGAL REVIEW**
- **Store declarations.** Data Safety and App Privacy forms must be filled from
  the shipped build, not from this document. **REQUIRES HUMAN REVIEW**
- **Retention.** `telemetryRetentionDays` exists in policy but no sweeper
  enforces it; `.kravinn/` currently persists indefinitely. Section 23 is
  **not** satisfied.
