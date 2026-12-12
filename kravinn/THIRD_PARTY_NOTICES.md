# Third-party notices

Kravinn includes open-source software. Each package below is used under its own
licence, and the copyright stays with its authors. Full licence texts ship with
each package in its distribution.

This file must be updated whenever a dependency is added or removed.

## Mobile app (Flutter)

| Package | Licence |
|---|---|
| Flutter SDK | BSD-3-Clause |
| `google_fonts` | Apache-2.0 |
| `lucide_icons` | ISC (icons: ISC, Lucide) |
| `flutter_svg` | MIT |
| `mobile_scanner` | BSD-3-Clause |
| `http` | BSD-3-Clause |
| `path_provider` | BSD-3-Clause |
| `web_socket_channel` | BSD-3-Clause |
| `firebase_core` | BSD-3-Clause |
| `firebase_auth` | BSD-3-Clause |
| `device_info_plus` | BSD-3-Clause |
| `crypto` | BSD-3-Clause |
| `flutter_secure_storage` | BSD-3-Clause |
| `flutter_lints` | BSD-3-Clause |

## Desktop app (Flutter)

| Package | Licence |
|---|---|
| Flutter SDK | BSD-3-Clause |
| `cupertino_icons` | MIT |
| `qr_flutter` | BSD-3-Clause |
| `google_fonts` | Apache-2.0 |
| `lucide_icons` | ISC |
| `crypto` | BSD-3-Clause |
| `file_picker` | MIT |
| `basic_utils` | MIT |

## Backend (Node.js)

| Package | Licence |
|---|---|
| `express` | MIT |
| `cors` | MIT |
| `ws` | MIT |
| `zod` | MIT |
| `dotenv` | BSD-2-Clause |
| `typescript` | Apache-2.0 |
| `tsx` | MIT |

## Web frontend (React)

| Package | Licence |
|---|---|
| `react`, `react-dom` | MIT |
| `framer-motion` | MIT |
| `lucide-react` | ISC |
| `vite` | MIT |

## Fonts

Kravinn renders text in **Plus Jakarta Sans**, **Space Grotesk**, **Playfair
Display** and **JetBrains Mono**, all four under the SIL Open Font License 1.1.
The licence text ships beside the font files, as `OFL.txt` in each app's
`assets/google_fonts` folder.

The fonts are bundled, not fetched. `google_fonts` used to pull them from
Google's servers the first time each was needed, which sent the user's IP
address to a third party every time the app started — a data-protection
disclosure, not just a licensing one. Both apps now ship the `.ttf` files and
set `GoogleFonts.config.allowRuntimeFetching = false` in `main()`, and
`mobile/test/no_outbound_requests_test.dart` fails the build if a required font
file goes missing or if runtime fetching is switched back on.

The fonts are excluded from `LICENSE`, which covers Kravinn's own proprietary
source. They remain under the OFL, and redistributing them under any other
terms is not permitted.

Neither app shows a licences screen, so this file and the `OFL.txt` beside the
fonts are the attribution of record.

## Checking for copyleft

No GPL, AGPL or LGPL dependency is present at the time of writing. Copyleft
licences can require publishing Kravinn's own source, so re-check before
shipping:

```bash
# Node projects
npx license-checker --summary

# Flutter projects
flutter pub deps --style=compact
```
