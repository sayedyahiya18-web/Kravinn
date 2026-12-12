import * as vscode from 'vscode';
import * as identity from './identity';
import { PairingPanel, PairingView } from './panel';
import { PairingService } from './pairing';
import { KravinnServer, localAddresses } from './server';
import { projectKey } from './scanner';

/**
 * Kravinn as an editor extension.
 *
 * The workspace folder is the project, so there is no folder picker and no
 * consent dialog: opening a folder in the editor is the consent, and nothing
 * is read until the user runs "Kravinn: Pair a phone". Serving is off until
 * asked for, which is the same rule the desktop build follows.
 */

let server: KravinnServer | null = null;
let pairing: PairingService | null = null;
let panel: PairingPanel | null = null;
let ticker: NodeJS.Timeout | null = null;
let status: vscode.StatusBarItem;
let output: vscode.OutputChannel;
let fingerprint = '';

/**
 * The code on screen and the QR payload built for it.
 *
 * Built once per code, not per tick. The payload carries the time it was
 * minted, so rebuilding it every second would change the QR every second and
 * a phone would be trying to scan a moving target.
 */
let lastCode = '';
let lastPayload = '';

export async function activate(context: vscode.ExtensionContext): Promise<void> {
  output = vscode.window.createOutputChannel('Kravinn');
  status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 100);
  status.command = 'kravinn.pair';
  context.subscriptions.push(output, status);

  context.subscriptions.push(
    vscode.commands.registerCommand('kravinn.pair', () => start(context, false)),
    vscode.commands.registerCommand('kravinn.stop', stop),
    vscode.commands.registerCommand('kravinn.disconnect', disconnect),
  );

  // The folder being served is the one that was open when serving started.
  // If the user opens a different one, the old folder must not keep being
  // served under the new window's name.
  context.subscriptions.push(
    vscode.workspace.onDidChangeWorkspaceFolders(() => {
      if (server) {
        output.appendLine('Workspace changed; stopped serving the previous folder.');
        stop();
      }
    }),
  );

  render();

  if (vscode.workspace.getConfiguration('kravinn').get<boolean>('serveOnStartup')) {
    await start(context, true);
  }

  context.subscriptions.push({ dispose: stop });
}

export function deactivate(): void {
  stop();
}

/**
 * Starts serving the open folder.
 *
 * [quiet] is set when this runs on startup: a window with no folder open is
 * an ordinary state then, not something to warn about.
 */
async function start(context: vscode.ExtensionContext, quiet: boolean): Promise<void> {
  const folder = vscode.workspace.workspaceFolders?.[0];
  if (!folder) {
    if (!quiet) {
      vscode.window.showWarningMessage('Kravinn has nothing to watch: open a folder first.');
    }
    return;
  }
  if (folder.uri.scheme !== 'file') {
    if (!quiet) {
      vscode.window.showWarningMessage('Kravinn can only watch a folder on this machine.');
    }
    return;
  }

  if (server) {
    // Already serving: just bring the pairing screen back.
    await showPanel();
    return;
  }

  const id = await vscode.window.withProgress(
    {
      location: vscode.ProgressLocation.Notification,
      title: 'Kravinn: preparing a secure certificate',
    },
    async () => identity.loadOrCreate(context.globalStorageUri.fsPath),
  );
  if (!id) {
    vscode.window.showErrorMessage(
      'Kravinn could not create the certificate it needs to serve securely.',
    );
    return;
  }
  fingerprint = id.fingerprint;

  const projectPath = folder.uri.fsPath;
  const port = configuredPort();

  pairing = new PairingService();
  mintCode(folder, port);

  const candidate = new KravinnServer(projectPath, folder.name, id, pairing, {
    onPairingChanged: () => {
      render();
      void updatePanel();
    },
    log: (message) => output.appendLine(message),
    lessonSourcesEnabled: () =>
      vscode.workspace.getConfiguration('kravinn').get<boolean>('shareChangedFilesForLessons') ?? false,
  });

  try {
    await candidate.start(port);
  } catch (error) {
    const detail = String(error);
    // The commonest cause by far is the desktop build already holding the
    // port. Naming it saves the user working that out.
    const hint = detail.includes('EADDRINUSE')
      ? `Port ${port} is already in use — the Kravinn desktop app may be running.`
      : `Kravinn could not start serving: ${detail}`;
    vscode.window.showErrorMessage(hint);
    pairing = null;
    return;
  }

  server = candidate;
  // Scan once now, so the first thing the phone asks for is already waiting.
  void server.prime().catch((error) => output.appendLine(`first scan failed: ${error}`));

  ticker = setInterval(tick, 1000);
  await showPanel();
  render();
  output.appendLine(`Serving ${projectPath} on port ${port}`);
}

function stop(): void {
  if (ticker) {
    clearInterval(ticker);
    ticker = null;
  }
  server?.dispose();
  server = null;
  pairing?.revokeAll();
  pairing = null;
  panel?.dispose();
  panel = null;
  lastCode = '';
  lastPayload = '';
  render();
}

function disconnect(): void {
  const folder = vscode.workspace.workspaceFolders?.[0];
  if (!pairing || !folder) {
    return;
  }
  // Disconnecting withdraws the session: the phone has to pair again, against
  // a fresh code, to get back in.
  pairing.revokeAll();
  mintCode(folder, configuredPort());
  vscode.window.showInformationMessage(
    'Phone disconnected. It has to be paired again to reconnect.',
  );
  void showPanel();
  render();
}

function tick(): void {
  const folder = vscode.workspace.workspaceFolders?.[0];
  if (!pairing || !folder) {
    return;
  }
  if (pairing.needsNewCode()) {
    mintCode(folder, configuredPort());
  }
  void updatePanel();
  render();
}

function configuredPort(): number {
  return vscode.workspace.getConfiguration('kravinn').get<number>('port') ?? 8080;
}

/** Mints a new code and builds the QR payload that carries it. */
function mintCode(folder: vscode.WorkspaceFolder, port: number): void {
  if (!pairing) {
    return;
  }
  lastCode = pairing.rotateCode();
  lastPayload = buildPayload(folder, port, lastCode);
}

function buildPayload(folder: vscode.WorkspaceFolder, port: number, code: string): string {
  const addresses = localAddresses();
  const host = addresses[0];
  // A QR carrying a guessed address sends the phone to whatever machine
  // happens to hold it, so without a real address there is no QR.
  if (!host) {
    return '';
  }

  const others = addresses.slice(1).join(',');
  const params = [
    `project=${encodeURIComponent(projectKey(folder.uri.fsPath))}`,
    `name=${encodeURIComponent(folder.name)}`,
  ];
  if (others) {
    params.push(`ips=${others}`);
  }
  if (fingerprint) {
    // The phone pins this and refuses any other certificate.
    params.push(`fp=${fingerprint}`);
  }

  return `kravinn-pairing://${host}:${port}/${code}-${Date.now()}?${params.join('&')}`;
}

function currentView(): PairingView | null {
  if (!pairing) {
    return null;
  }
  return {
    payload: lastPayload,
    code: lastCode,
    connected: pairing.connectedLabel,
  };
}

async function showPanel(): Promise<void> {
  const view = currentView();
  if (!view || !pairing) {
    return;
  }
  panel ??= new PairingPanel();
  await panel.show(view, pairing.secondsRemaining);
}

async function updatePanel(): Promise<void> {
  const view = currentView();
  if (!panel || !view || !pairing) {
    return;
  }
  await panel.update(view, pairing.secondsRemaining);
}

function render(): void {
  if (!server || !pairing) {
    status.text = '$(device-mobile) Kravinn: off';
    status.tooltip = 'Serve this workspace to your phone';
    status.show();
    return;
  }
  if (pairing.hasActiveSession) {
    status.text = `$(device-mobile) Kravinn: ${pairing.connectedLabel || 'paired'}`;
    status.tooltip = 'A phone is reading this workspace';
  } else {
    status.text = '$(device-mobile) Kravinn: waiting';
    status.tooltip = 'Waiting for a phone to pair';
  }
  status.show();
}
