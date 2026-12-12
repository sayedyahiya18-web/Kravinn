import React from 'react';
import {
  Monitor,
  Smartphone,
  Wifi,
  Terminal,
  Check,
} from 'lucide-react';
import manifest from './download-manifest.json';

/** What `scripts/package-desktop.ps1` writes after a build. */
type PlatformBuild = {
  available: boolean;
  file?: string;
  sizeBytes?: number;
  sizeLabel?: string;
  sha256?: string;
  builtOn?: string;
};

const windowsBuild = manifest.windows as PlatformBuild;
const windowsZip = (manifest as { windowsZip?: PlatformBuild }).windowsZip;

/** Written by `scripts/package-android.ps1`; absent until a build is published. */
const androidBuild =
  (manifest as { android?: PlatformBuild & { minSdk?: string } }).android;

export const App: React.FC = () => {
  // What to expect on first run is shown only after somebody has chosen to
  // download. Up front it read as a wall of warnings about Windows, which is a
  // strange way to greet a visitor who has not decided anything yet.
  const [started, setStarted] = React.useState(false);

  // Which file was taken, so only the relevant steps are explained. The zip is
  // the default: browsers discard an unrecognised .exe outright, and a download
  // that never lands is worse than one extra step.
  const [tookInstaller, setTookInstaller] = React.useState(false);

  // The APK has its own first-run steps — allowing an install from the
  // browser, and Play Protect — so it gets its own flag rather than reusing
  // the Windows one.
  const [startedApk, setStartedApk] = React.useState(false);

  return (
    <div className="page-wrapper">
      {/* Header / Navbar */}
      <header className="site-header">
        <a href="#" className="brand-group">
          <svg
            className="brand-logo-icon"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth="3.2"
            strokeLinecap="round"
            strokeLinejoin="round"
          >
            <path d="M4 4v16" />
            <path d="M18 4L4 12l14 8" />
          </svg>
          <span className="brand-title">kravinn</span>
        </a>
        <span className="version-badge">v{manifest.version}</span>
      </header>

      {/* Main Hero Section */}
      <main className="hero-container">
        <div className="hero-tag">KRAVINN FOR DESKTOP</div>

        <h1 className="hero-headline">
          <span>Your project on your desk.</span>
          <span>Live on your phone.</span>
        </h1>

        <p className="hero-subtitle">
          Install the desktop app, scan the pairing code once, and every project you
          connect streams to the Kravinn app in real time.
        </p>

        {/* Shown once the download has started: the moment these three things
            actually matter, and the moment somebody is willing to read them. */}
        {started && (
          <div className="afterdownload-card">
            <div className="afterdownload-head">
              <Check size={15} />
              <span>
                {tookInstaller
                  ? 'Download started — then open the installer'
                  : 'Download started — then unzip it'}
              </span>
            </div>
            <ul>
              {!tookInstaller && (
                <li>
                  <strong>Extract the zip first</strong> — click{' '}
                  <em>Extract all</em> in Explorer, then open the extracted{' '}
                  <em>Kravinn</em> folder and run <em>Kravinn.exe</em>. Opening
                  the exe from inside the zip fails with{' '}
                  <em>flutter_windows.dll was not found</em>: Windows copies
                  out only that one file, and the app needs the whole folder.
                </li>
              )}
              <li>
                Windows may say the publisher is unrecognised. Choose{' '}
                <em>More info</em> → <em>Run anyway</em>.
              </li>
              <li>
                Allow it through the firewall on private networks, so your phone
                can reach it.
              </li>
              {tookInstaller && (
                <li>
                  If the file never appears, your browser discarded it — reopen
                  its downloads list and choose <em>Keep</em>, or use the ZIP
                  instead.
                </li>
              )}
            </ul>
          </div>
        )}

        {/* Both halves of Kravinn, each downloadable on its own. The PC app
            is what watches a folder; the phone app is what you watch it from.
            Neither is useful without the other, so both are shown together
            rather than the phone being hidden behind a store badge. */}
        <div className="apps-grid">
          {/* --- PC --- */}
          <div className="app-card">
            <div className="app-card-head">
              <Monitor size={17} />
              <div>
                <h3>For your PC</h3>
                <p>Watches the project folder and serves it to your phone.</p>
              </div>
            </div>
            {windowsBuild.available ? (
              <>
                <a
                  href={windowsZip?.available ? windowsZip.file : windowsBuild.file}
                  className="app-card-btn"
                  download
                  onClick={() => setStarted(true)}
                >
                  Download for Windows
                </a>
                <span className="app-card-meta">
                  {/* Read from the build, never typed. */}
                  ZIP · {windowsZip?.sizeLabel ?? windowsBuild.sizeLabel} ·
                  {' '}Windows 10 and later · x64
                </span>
                {windowsZip?.available && (
                  <a
                    href={windowsBuild.file}
                    className="zip-fallback"
                    download
                    onClick={() => {
                      setStarted(true);
                      setTookInstaller(true);
                    }}
                  >
                    Prefer an installer? Get the setup .exe ({windowsBuild.sizeLabel})
                  </a>
                )}
              </>
            ) : (
              <>
                <span className="app-card-btn is-disabled" aria-disabled="true">
                  Windows build coming shortly
                </span>
                <span className="app-card-meta">
                  Not published yet — run the packaging script to publish it.
                </span>
              </>
            )}
          </div>

          {/* --- Phone --- */}
          <div className="app-card">
            <div className="app-card-head">
              <Smartphone size={17} />
              <div>
                <h3>For your phone</h3>
                <p>Scan the pairing code, then watch your project from anywhere.</p>
              </div>
            </div>
            {androidBuild?.available ? (
              <>
                <a
                  href={androidBuild.file}
                  className="app-card-btn"
                  download
                  onClick={() => setStartedApk(true)}
                >
                  Download for Android
                </a>
                <span className="app-card-meta">
                  APK · {androidBuild.sizeLabel} · {androidBuild.minSdk ?? 'Android 6.0 and later'}
                </span>
              </>
            ) : (
              <>
                <span className="app-card-btn is-disabled" aria-disabled="true">
                  Android build coming shortly
                </span>
                <span className="app-card-meta">
                  Not published yet — run the packaging script to publish it.
                </span>
              </>
            )}
          </div>
        </div>

        {/* What to expect when installing an APK from outside the Play Store.
            Shown only once somebody has taken it — the same rule the Windows
            steps follow. */}
        {startedApk && (
          <div className="afterdownload-card">
            <div className="afterdownload-head">
              <Check size={15} />
              <span>Download started — then open the APK</span>
            </div>
            <ul>
              <li>
                Open the downloaded file. Android will ask whether to allow
                installing apps from your browser — allow it once.
              </li>
              <li>
                Play Protect may warn that the app is unrecognised, because it
                did not come from the Play Store. Choose <em>Install anyway</em>.
              </li>
              <li>
                Keep the phone on the same Wi-Fi as your PC, then scan the code
                the desktop app shows.
              </li>
            </ul>
          </div>
        )}

        {/* Platforms with no build yet — said plainly rather than shown as
            downloads that quietly go nowhere. */}
        <div className="platforms-group">
          <div className="platform-badge is-unavailable">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="currentColor">
              <path d="M18.71 19.5c-.83 1.24-1.71 2.45-3.05 2.47-1.34.03-1.77-.79-3.29-.79-1.53 0-2 .77-3.27.82-1.31.05-2.3-1.32-3.14-2.53C4.25 17 2.94 12.45 4.7 9.39c.87-1.52 2.43-2.48 4.12-2.51 1.28-.02 2.5.87 3.29.87.78 0 2.26-1.07 3.81-.91.65.03 2.47.26 3.64 1.98-.09.06-2.17 1.28-2.15 3.81.03 3.02 2.65 4.03 2.68 4.04-.03.07-.42 1.44-1.38 2.83M15.97 4.54c.64-.78 1.08-1.85.96-2.93-.93.04-2.07.62-2.74 1.4-.59.69-1.11 1.79-.97 2.85 1.05.08 2.11-.53 2.75-1.32z" />
            </svg>
            <span>macOS</span>
            <span className="badge-tag">Not yet</span>
          </div>

          <div className="platform-badge is-unavailable">
            <Terminal size={15} />
            <span>Linux</span>
            <span className="badge-tag">Not yet</span>
          </div>

          <div className="platform-badge is-unavailable">
            <Smartphone size={15} />
            <span>iPhone</span>
            <span className="badge-tag">Not yet</span>
          </div>
        </div>

      </main>

      {/* Bottom Wi-Fi Security Banner */}
      <footer className="site-footer">
        <div className="wifi-banner-card">
          <Wifi size={20} className="wifi-icon" />
          <div className="wifi-banner-text">
            <strong>Your phone and computer must be on the same Wi-Fi.</strong> Kravinn pairs directly between your two devices, so nothing travels over the internet — which also means pairing will not work over mobile data.
          </div>
        </div>

        {/* The privacy notice needs a reachable link, not just a hosted file:
            store reviewers look for one, and so does anyone deciding whether to
            point this at their own source code. */}
        <nav className="site-legal">
          <a href="/privacy">Privacy notice</a>
        </nav>
      </footer>
    </div>
  );
};

export default App;
