import * as crypto from 'crypto';
import * as vscode from 'vscode';
import QRCode from 'qrcode';

/**
 * The pairing screen, shown as an editor tab.
 *
 * White on black glass, the same as the desktop app: no accent colours and no
 * glow. The QR is drawn on a white plate because a scanner needs the contrast,
 * not because the design has colour in it.
 *
 * The page is rebuilt only when the code or the connection changes. The
 * countdown is posted to the page each second and updated in place, so the
 * QR a phone is trying to scan never redraws underneath it.
 */
export interface PairingView {
  /** The `kravinn-pairing://` payload, fixed for the life of the code. */
  payload: string;
  code: string;
  connected: string;
}

export class PairingPanel {
  private panel: vscode.WebviewPanel | null = null;
  private shown: PairingView | null = null;

  async show(view: PairingView, seconds: number): Promise<void> {
    if (!this.panel) {
      this.panel = vscode.window.createWebviewPanel(
        'kravinn.pairing',
        'Kravinn',
        vscode.ViewColumn.Active,
        { enableScripts: true, retainContextWhenHidden: true },
      );
      this.panel.onDidDispose(() => {
        this.panel = null;
        this.shown = null;
      });
    } else {
      this.panel.reveal();
    }
    this.shown = view;
    this.panel.webview.html = await this.render(view, seconds);
  }

  /** Redraws only if the code or connection changed; otherwise ticks the clock. */
  async update(view: PairingView, seconds: number): Promise<void> {
    if (!this.panel) {
      return;
    }
    const same =
      this.shown !== null &&
      this.shown.payload === view.payload &&
      this.shown.code === view.code &&
      this.shown.connected === view.connected;

    if (same) {
      void this.panel.webview.postMessage({ seconds });
      return;
    }
    this.shown = view;
    this.panel.webview.html = await this.render(view, seconds);
  }

  dispose(): void {
    this.panel?.dispose();
    this.panel = null;
    this.shown = null;
  }

  private async render(view: PairingView, seconds: number): Promise<string> {
    const nonce = crypto.randomBytes(16).toString('base64');
    const spaced = view.code ? `${view.code.slice(0, 3)} ${view.code.slice(3)}` : '';

    let qr = '';
    if (view.payload) {
      qr = await QRCode.toDataURL(view.payload, { margin: 0, width: 320 });
    }

    const body = view.connected
      ? `<p class="status">Connected to ${escapeHtml(view.connected)}.</p>
         <p class="hint">This workspace is being served to that phone. Run
         <b>Kravinn: Disconnect the paired phone</b> to stop.</p>`
      : qr
        ? `<img class="qr" src="${qr}" alt="Pairing QR code" />
           <p class="label">OR ENTER THIS CODE</p>
           <p class="code">${escapeHtml(spaced)}</p>
           <p class="hint">Expires in <span id="left">${countdown(seconds)}</span></p>`
        : `<p class="status">No network address yet.</p>
           <p class="hint">Kravinn needs a network connection so your phone can
           reach this machine. It will show a code as soon as one is found.</p>`;

    return `<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy"
      content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'nonce-${nonce}';">
<style>
  :root { color-scheme: dark; }
  body {
    margin: 0; padding: 48px 24px;
    background: #030304; color: #fff;
    font-family: "Segoe UI", system-ui, sans-serif;
    display: flex; flex-direction: column; align-items: center; text-align: center;
  }
  h1 { font-size: 22px; font-weight: 700; margin: 0 0 6px; letter-spacing: -0.01em; }
  .sub { color: rgba(255,255,255,0.62); font-size: 13px; margin: 0 0 32px; }
  .qr { width: 260px; height: 260px; background: #fff; border-radius: 18px; padding: 16px; }
  .label { color: rgba(255,255,255,0.42); font-size: 11px; letter-spacing: 0.14em; margin: 28px 0 8px; }
  .code {
    font-size: 30px; font-weight: 700; letter-spacing: 0.18em; margin: 0;
    background: rgba(255,255,255,0.06); border: 1px solid rgba(255,255,255,0.10);
    border-radius: 14px; padding: 14px 26px;
  }
  .hint { color: rgba(255,255,255,0.42); font-size: 12px; margin-top: 14px; }
  .status { font-size: 15px; font-weight: 600; margin: 0; }
</style></head>
<body>
  <h1>Kravinn</h1>
  <p class="sub">Scan this with the Kravinn app on your phone.</p>
  ${body}
  <script nonce="${nonce}">
    window.addEventListener('message', (event) => {
      const left = document.getElementById('left');
      const s = event.data && event.data.seconds;
      if (left && typeof s === 'number') {
        const m = Math.floor(s / 60);
        const r = String(s % 60).padStart(2, '0');
        left.textContent = m + ':' + r;
      }
    });
  </script>
</body></html>`;
  }
}

function countdown(seconds: number): string {
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;
}

function escapeHtml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}
