# Kravinn threat model

Draft for professional security review. Describes the system as implemented on
21 August 2026, not an aspiration.

## System boundary

```
Project folder (untrusted input)
  → ProjectSandbox        canonical path check, link/UNC refusal
  → Scanner               metadata only, resource-capped
  → SecretRedactor        credential shapes masked at source
  → DataClassifier        PUBLIC / INTERNAL / PERSONAL / SENSITIVE / SECRET
  → ExportGate            the only path out of the desktop
  → PairingService        code-verified session, 12h expiry
  → HTTP :8080 (LAN)      cleartext — see T-12
  → Mobile app
```

## Trust assumptions

- The desktop OS account is trusted. Kravinn cannot defend against malware
  already running as the user.
- The user is authorised to read the project they select.
- The local network is **not** trusted.
- The scanned project is **not** trusted.

---

## Threats

### T-01 Attacker on the same Wi-Fi
**Impact** Full project inventory disclosure. **Likelihood** High — cafés, coworking, hotels.
**Mitigation** `/pair` verifies the on-screen code; every other endpoint requires a session token. Wrong codes lock pairing for 5 minutes after 5 attempts. Per-IP rate limiting at 120 req/min.
**Residual** The port is discoverable and responds. An attacker who can see the user's screen can pair. **MEDIUM**

### T-02 Malicious paired device
**Impact** Reads whatever the export policy allows.
**Mitigation** Sessions expire after 12h and are revoked when the code rotates or the user disconnects. Capability endpoints are a fixed set; there is no execution surface.
**Residual** A paired device sees all permitted telemetry for as long as its session lives. **MEDIUM**

### T-03 Stolen phone
**Impact** Attacker inherits a live session.
**Mitigation** Session expiry; desktop-side disconnect revokes.
**Residual** The token is stored in ordinary app storage, not the Keystore, and survives until expiry. **HIGH — see remaining risks**

### T-04 Compromised desktop
**Impact** Total.
**Mitigation** Out of scope by assumption.
**Residual** Accepted. **N/A**

### T-05 Malicious project repository
**Impact** Reading files outside the project — SSH keys, other clients' code.
**Mitigation** `ProjectSandbox` resolves every path through `resolveSymbolicLinks` and requires it to land inside the canonical root. Symlinks are refused entirely (`followSymlinks: false`). `.ssh`, `.aws`, `.gnupg`, `.kube`, `.netrc` and similar are refused even inside the root. Prefix-collision (`/app` vs `/app-secrets`) is handled by requiring a separator.
**Residual** Low. Covered by 8 tests. **LOW**

### T-06 Malicious dependency
**Impact** Arbitrary code in Kravinn's own process.
**Mitigation** 20 direct dependencies, all mainstream, no analytics/ads/crash SDKs. Documented in `THIRD_PARTY_NOTICES.md`.
**Residual** No SBOM or automated CVE scanning yet. **MEDIUM**

### T-07 Symlink / junction / UNC escape
**Impact** As T-05.
**Mitigation** UNC (`\\server\share`) and device paths (`\\?\`, `\\.\`) rejected before any filesystem call. Depth capped at 24 to stop link loops.
**Residual** Windows junction behaviour is asserted by test but the symlink test self-skips without privilege. **LOW**

### T-08 Secret accidentally scanned
**Impact** A credential in the project reaches the phone or `.kravinn/`.
**Mitigation** Two layers. `SecretRedactor` masks credential shapes as evidence is constructed. `DataClassifier` marks `pubspec_raw`, `package`, `env`, `token`, `secret`, `password`, `*key*` as SECRET, and the ExportGate drops SECRET **regardless of any setting**. `.env.example` yields key names only, never values.
**Residual** Detection is pattern-based; a novel secret format could pass. **MEDIUM**

### T-09 AI data exfiltration
**Impact** Project data reaching a third-party model.
**Mitigation** Kravinn contains no AI/LLM integration — verified by inspection. `allowAiExport` defaults false. Agent instruction files are written only after explicit opt-in.
**Residual** Once agent sharing is on, whatever the user's own agent does with the files is outside Kravinn's control. **MEDIUM — disclosed**

### T-10 Credential theft from Kravinn
**Impact** Pairing secret reuse.
**Mitigation** Codes are `Random.secure`, single-active, rotate on a timer, and are compared in constant time. Sessions are 256-bit random.
**Residual** Codes and tokens live in process memory and ordinary app storage. **HIGH — see remaining risks**

### T-11 Token replay
**Impact** Reuse of a captured token.
**Mitigation** Tokens are per-session and per-service-instance; a token minted elsewhere is rejected (tested). Expiry bounds the window.
**Residual** On cleartext HTTP a token can be captured in transit and replayed until expiry. **HIGH — follows from T-12**

### T-12 Man in the middle
**Impact** Telemetry and session token observable and modifiable on the LAN.
**Mitigation** **None.** Transport is plain HTTP.
**Residual** **CRITICAL — the largest open gap. See remaining risks.**

### T-13 Insider misuse
**Impact** An authorised user scanning code they should not.
**Mitigation** Out of technical scope; disclosed in `PRIVACY.md`.
**Residual** Policy matter. **REQUIRES HUMAN REVIEW**

### T-14 Rogue mobile client
**Impact** A hand-written client calling the API.
**Mitigation** Same authentication as any client. Endpoints are a fixed capability set — no path parameters, no file reads, no execution.
**Residual** A valid session can call every permitted endpoint. Acceptable. **LOW**

### T-15 Malicious local process
**Impact** Another process on the machine pairs with itself.
**Mitigation** Requires the on-screen code.
**Residual** Local malware can screen-scrape the code. Accepted under T-04. **MEDIUM**

### T-16 Leakage through logs
**Impact** Secrets in console or audit output.
**Mitigation** Audit entries carry an event name and a short description, never payloads, and are truncated at 200 chars. A test asserts blocked secrets do not appear in the log. Nothing is written to disk.
**Residual** `debugPrint` elsewhere in the codebase is not centrally audited. **LOW**

### T-17 Leakage through crash reports
**Impact** N/A.
**Mitigation** No crash-reporting SDK exists.
**Residual** None while that holds. **LOW**

---

## Data that can never leave the desktop

Enforced in `ExportGate`, unconditional:

- Raw manifest contents (`pubspec_raw`, parsed `package.json`)
- Anything classified SECRET — API keys, tokens, passwords, private keys
- Absolute filesystem paths
- The complete file tree
- Git remote URLs
- Process IDs and memory figures

## Data that leaves only with an explicit setting

| Data | Setting | Default |
|---|---|---|
| Project memory | `allowMemoryExport` | off |
| File contents | `allowSourceExport` | off |
| Real author names | `allowAuthorExport` | off (pseudonymised) |
| Anything to an AI provider | `allowAiExport` | off |
| Files written into the repo | agent sharing toggle | off |

## Data that leaves by default

Metadata only: project name, tech stack, counts, dependency names, branch,
commit hashes and messages, pseudonymised authors, changed-file names and line
counts, test presence, decisions with their evidence, completion metrics.
