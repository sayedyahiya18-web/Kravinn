# Microsoft Store submission notes

Everything here is text to paste into Partner Center, plus the values that must
be replaced in `pubspec.yaml` before a package is uploaded.

Keep this file in step with what the app does. If a capability is added or
dropped, the justification below is wrong until it is rewritten.

---

## 1. Identity — done

Taken from Partner Center → Product → Product identity and set in
`desktop_app/pubspec.yaml` under `msix_config`. Verified present in the built
package's AppxManifest.

| Field | Value |
| --- | --- |
| `identity_name` | `Kravinn.Kravinn` |
| `publisher` | `CN=12B2F18F-582A-4DAA-B48A-C0B8600EDB43` |
| `publisher_display_name` | `Kravinn` |

`msix_version` is `1.0.0.0`. The Store requires the fourth part to be `0`, so
increment the third for updates: `1.0.1.0`, `1.0.2.0`.

Rebuild after editing: `dart run msix:create`.

---

## 2. Restricted capability justification

Partner Center asks why the app needs each restricted capability. `runFullTrust`
is the only one Kravinn declares.

> Kravinn is a Win32 desktop application packaged with MSIX. It requires
> `runFullTrust` for two reasons.
>
> First, it reads the session transcript files that AI coding agents write into
> the user's home folder, at `%USERPROFILE%\.claude\projects\*\*.jsonl`. These
> are the source of the token and cost figures the product reports. They are
> outside any folder the user selects through a file picker, so broker-mediated
> access does not reach them, and the feature cannot work without full-trust
> file access.
>
> Second, the app runs a local HTTPS server bound to the machine's LAN address
> so that the user's own phone, running the companion Kravinn mobile app, can
> read the telemetry over their local network. The server accepts inbound
> connections on port 8080 and requires an out-of-band pairing code plus
> explicit approval on the desktop before serving anything.
>
> Kravinn reads project folders the user explicitly selects and never uploads
> project data anywhere. This desktop application makes no outbound network
> requests at all — it has no sign-in and no telemetry of its own; the only
> socket it opens is the local server described above. It also writes nothing
> into the folders it reads: what it works out about a project is kept in the
> application's own settings directory under %APPDATA%.

## 3. Other declared capabilities

| Capability | Why |
| --- | --- |
| `privateNetworkClientServer` | The paired phone connects inbound over the local network to read telemetry. This is the only network capability the app declares. |

`internetClient` is deliberately **not** declared. It was, with the
justification "Firebase Authentication sign-in" — which describes the companion
phone app, not this one. This application has no sign-in and makes no outbound
request of any kind, so the capability asked for access it never used and
contradicted section 2 on the same page.
`test/no_outbound_requests_test.dart` now fails the build if any outbound call,
HTTP client, or network dependency is added, or if the capability comes back.

---

## 4. Privacy policy URL

Supply it. This app collects nothing itself, but it reads files on the user's
machine and the notice is what discloses that. The same document covers the
companion phone app, which does have sign-in.

The page is generated from `kravinn/PRIVACY.md` by
`desktop_website/scripts/build-legal.mjs` and runs as part of
`npm run build`, so the hosted document cannot drift from the one in the repo.

Live and verified (HTTP 200):

```
https://desktopwebsite.vercel.app/privacy
```

That is the URL to paste into the submission form. If you later put a custom
domain on the site, update it here and in the listing.

`/privacy-policy` is rewritten to the same page, since submission forms and
reviewers reach for either.

---

## 5. Data handling declarations

Answer these about **this app**, the Windows desktop application. An earlier
version of this section described the companion phone app instead and claimed
the desktop collected an email address for sign-in. It has no sign-in at all —
one screen, no account, no Firebase dependency. What this app actually does:

- **Collects personal data:** no. There is no account, no sign-in and no
  telemetry. Nothing is transmitted anywhere.
- **Shared with third parties:** no. The app makes no outbound network request
  of any kind, which is why `internetClient` is not declared.
- **Project data:** never leaves the user's devices. It travels only from their
  PC to a phone they have paired, over their own local network, after they
  approve that device on this machine.
- **Reads the user's files:** yes — the project folder they select, and the AI
  agent session transcripts in their home folder at
  `%USERPROFILE%\.claude\projects`. Both are disclosed in the privacy notice
  under *What Kravinn reads*, and the second is the reason `runFullTrust` is
  needed.
- **Writes the user's files:** no. Nothing is created or modified inside a
  folder the user selects. What the app works out is kept in
  `%APPDATA%\.kravinn`.
- **Account deletion:** not applicable to this app — there is no account. The
  companion phone app has in-app deletion, and the privacy notice links a web
  page for requests without installing anything.

---

## 6. Still to prepare

- Screenshots for the Store listing (desktop app, 1366×768 or larger).
- Support contact email.
- Age rating questionnaire.

---

## 7. Sideload results

The package was registered from loose files (Developer Mode, no certificate) and
run as a real packaged app. Results:

| Check | Result |
| --- | --- |
| Starts as a packaged app | Yes — `Kravinn.Kravinn_1.0.0.0_x64__f99qxxnr4jsdp` |
| Listens for the phone on `0.0.0.0:8080` | Yes, TLS handshake and auth gate both fine |
| `%APPDATA%\.kravinn` redirected? | **No.** It read and wrote the real path; the package's `LocalCache\Roaming` stayed empty, so the certificate and approved devices survive and nobody re-pairs |
| File access outside the package | Yes — it scanned and wrote into the project on `E:\`, a different volume |
| Appears in Start Menu / search | Yes, as "Kravinn" |
| Live scan timer fires | Yes — launched 22:43:56, project rescanned 22:44:08 |

To repeat it: `dart run msix:create`, extract `Kravinn.msix` to
`build/msix-dev`, then
`Add-AppxPackage -Register build\msix-dev\AppxManifest.xml`.

One step is left to you, and it takes a minute: **pair your phone to the
packaged app and open Token Utilization.** That is the only direct confirmation
that the packaged container reads `%USERPROFILE%\.claude`. Everything around it
checks out, and the app writes to a path inside `%USERPROFILE%` without
redirection, so there is no mechanism left that would block it — but it is worth
seeing the number.

---

## 8. Notes for certification

Paste this into **Notes for certification** on the submission. It matters more
than usual here: Kravinn pairs with a phone, and a certification tester will not
have one. Without these notes the app can look non-functional and be rejected.

> Kravinn is the desktop half of a two-device tool. This app reads a project
> folder on the PC and serves what it finds to the user's own phone, which runs
> the companion Kravinn mobile app over the same local network.
>
> **Please read this before testing:** the readout — file counts, dependencies,
> git history, what the user's AI coding agents spent — is displayed on the
> phone, not on this desktop app. The desktop window's job is to choose a
> folder, scan it, and produce a pairing code. It is not a dashboard and does
> not show project figures. A tester without a phone will see a pairing screen,
> and that is the app working correctly.
>
> To verify it works, with no phone required:
>
> 1. Launch Kravinn. It opens on a screen asking you to connect a project.
> 2. Click **Connect a project** and choose any folder containing source code.
> 3. A dialog lists exactly what will be read before anything is read. Accept
>    it.
> 4. The app scans the folder and then displays a six-digit pairing code and a
>    QR code. **Reaching this screen is the pass condition** — the code is only
>    minted once the folder has been opened and scanned successfully.
> 5. Click **New code** to confirm it mints a fresh one, and **Open another
>    folder** to confirm you can switch projects.
>
> There is no sign-in on the desktop app, so no test account is required.
>
> The app listens on TCP port 8080 so the companion phone can reach it. Windows
> may prompt for firewall access on first run; allowing it is optional for the
> test above. Nothing is served on that port without the six-digit code being
> entered on a phone and a human clicking approve on this desktop.
>
> Kravinn makes no outbound network requests. It reads only the folder the user
> selects and the AI agent session transcripts in the user's own home folder,
> both disclosed in the privacy notice. It writes nothing into the folder it
> reads.

### Why `runFullTrust` is requested

If asked separately, the justification is in section 2 above.

---

## 9. Submission field values

Ready to paste.

| Field | Value |
| --- | --- |
| Category | Developer tools |
| Subcategory | Development kits |
| Privacy policy URL | `https://desktopwebsite.vercel.app/privacy` |
| Website | `https://desktopwebsite.vercel.app` |
| Support contact | *(your email — required)* |
| Pricing | Free |
| Markets | All, unless you have a reason to narrow it |
| Device family | Windows 10/11 desktop, x64 |
| Minimum OS | 10.0.17763.0 (set by the package) |

**Short description** (used in search results):

> See what AI coding agents are doing to your project, and what they cost.

**Description:**

> Kravinn is the desktop half of a two-device tool. It reads a project folder on
> your PC — files, lines of code, dependencies, git history — along with the
> session logs your AI coding agents write, and streams all of it to your phone
> running the Kravinn mobile app.
>
> This app is where you choose the folder and approve your phone. The readout —
> what changed, what your agents spent, the decisions already in your code —
> appears on the phone.
>
> The connection is direct, over your own Wi-Fi, encrypted, and only after you
> approve the device here. There is no server in the middle and your project is
> never uploaded.
>
> Kravinn reads your project. It does not write to it at all — nothing in the
> folder you choose is created, changed, moved or deleted. What Kravinn works
> out about a project it keeps in its own settings folder on your computer, not
> next to your code.
