import * as https from 'https';
import * as os from 'os';
import { IncomingMessage, ServerResponse } from 'http';
import { PairingService } from './pairing';
import { ServerIdentity } from './identity';
import { collectLessonSources } from './lessons';
import { ProjectDetails, projectKey, scan } from './scanner';

/**
 * The only way into this machine.
 *
 * Every route is behind a session token except the pairing routes themselves,
 * and an unauthorised answer is identical whatever was asked for: telling an
 * unpaired caller which paths exist is telling it what is worth attacking.
 */
const UNAUTHORISED = JSON.stringify({
  status: 'unauthorized',
  reason: 'pair this device first',
});

const MAX_REQUEST_BYTES = 256 * 1024;
const SCAN_MAX_AGE_MS = 10000;

/**
 * How long a client may take to send a request before the socket is dropped.
 * A connection that opens and then trickles bytes would otherwise hold a
 * handle for as long as it liked.
 */
const HEADERS_TIMEOUT_MS = 10000;
const REQUEST_TIMEOUT_MS = 15000;

export interface ServerEvents {
  onPairingChanged(): void;
  log(message: string): void;
  /** Whether the user has allowed recently changed files to be read for lessons. */
  lessonSourcesEnabled(): boolean;
}

export class KravinnServer {
  private server: https.Server | null = null;
  private cached: ProjectDetails | null = null;
  private cachedAt = 0;
  private scanning: Promise<ProjectDetails> | null = null;

  constructor(
    private readonly projectPath: string,
    private readonly projectName: string,
    private readonly identity: ServerIdentity,
    readonly pairing: PairingService,
    private readonly events: ServerEvents,
  ) {}

  async start(port: number): Promise<void> {
    await new Promise<void>((resolve, reject) => {
      const server = https.createServer(
        {
          cert: this.identity.certificatePem,
          key: this.identity.privateKeyPem,
          // Nothing older than 1.2 answers. The phone speaks 1.3.
          minVersion: 'TLSv1.2',
        },
        (req, res) => {
          this.handle(req, res).catch((error) => {
            // A failed request must never take the extension host down.
            this.events.log(`request failed: ${String(error)}`);
            if (!res.headersSent) {
              send(res, 500, { status: 'error' });
            } else {
              res.destroy();
            }
          });
        },
      );

      server.headersTimeout = HEADERS_TIMEOUT_MS;
      server.requestTimeout = REQUEST_TIMEOUT_MS;
      // A TLS handshake that never completes is not a request and would not
      // be caught by the timeouts above.
      server.on('tlsClientError', (_error, socket) => socket.destroy());

      server.on('error', reject);
      server.listen(port, '0.0.0.0', () => {
        server.removeListener('error', reject);
        this.server = server;
        resolve();
      });
    });
  }

  dispose(): void {
    this.server?.close();
    this.server = null;
  }

  private async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const url = new URL(req.url ?? '/', 'https://localhost');
    const route = url.pathname.replace(/\/+$/, '') || '/';

    // --- Pairing: the only routes reachable without a token ---
    if (route === '/api/pair' || route === '/pair') {
      if (req.method !== 'POST') {
        send(res, 405, { status: 'method_not_allowed' });
        return;
      }
      const body = await readBody(req);
      const offered = String(body.code ?? body.pin ?? '');
      const deviceId = String(body.deviceId ?? '');
      const label = String(body.deviceName ?? body.label ?? 'A phone');

      const result = this.pairing.claim(offered, deviceId, label);
      this.events.onPairingChanged();

      if (!result.ok) {
        send(res, 401, { status: 'rejected', reason: result.reason });
        return;
      }
      send(res, 200, {
        status: 'paired',
        token: result.token,
        expiresAt: new Date(result.expiresAt).toISOString(),
        projectKey: projectKey(this.projectPath),
        projectName: this.projectName,
      });
      return;
    }

    if (route === '/pair/status' || route === '/api/pair/status') {
      send(res, 200, {
        paired: this.pairing.hasActiveSession,
        secondsRemaining: this.pairing.secondsRemaining,
      });
      return;
    }

    // --- Everything else needs a session ---
    const token = bearer(req) ?? url.searchParams.get('token') ?? undefined;
    if (!this.pairing.session(token)) {
      res.writeHead(401, { 'content-type': 'application/json' });
      res.end(UNAUTHORISED);
      return;
    }

    switch (route) {
      case '/':
      case '/api/project':
      case '/project': {
        send(res, 200, await this.details());
        return;
      }
      case '/api/lessons/sources':
      case '/lessons/sources': {
        // Source files for a lesson on the phone. Off until the user turns it
        // on in the extension's settings. A POST carries the scope and the
        // paths already taught; a GET is the recent-changes form.
        const body = req.method === 'POST' ? await readBody(req) : {};
        send(res, 200, await collectLessonSources(
          this.projectPath,
          this.events.lessonSourcesEnabled(),
          {
            scope: body.scope === 'all' ? 'all' : 'recent',
            exclude: Array.isArray(body.exclude) ? body.exclude.map(String) : [],
          },
        ));
        return;
      }
      case '/api/decisions':
      case '/agent/review':
      case '/api/agent/review':
      case '/api/token-telemetry':
      case '/token-telemetry': {
        // These panels are served by the desktop build and have no equivalent
        // reading in the editor yet. Saying so is the honest answer; an empty
        // list dressed as data would read on the phone as "nothing happened".
        send(res, 200, { status: 'not_available_here', source: 'vscode-extension' });
        return;
      }
      default: {
        send(res, 404, { status: 'unknown_route' });
        return;
      }
    }
  }

  /** The last scan, refreshed when it has aged past [SCAN_MAX_AGE_MS]. */
  private async details(): Promise<ProjectDetails> {
    if (this.cached && Date.now() - this.cachedAt < SCAN_MAX_AGE_MS) {
      return this.cached;
    }
    // One scan at a time: two overlapping walks of the same tree cost twice
    // and produce the same answer.
    if (!this.scanning) {
      this.scanning = scan(this.projectPath)
        .then((details) => {
          this.cached = details;
          this.cachedAt = Date.now();
          return details;
        })
        .finally(() => {
          this.scanning = null;
        });
    }
    return this.scanning;
  }

  /** Warms the cache so the first phone request is answered immediately. */
  async prime(): Promise<void> {
    await this.details();
  }
}

/**
 * The session token, however the client sends it. The Kravinn phone app sends
 * `X-Kravinn-Token`; a Bearer header is accepted for tooling.
 */
function bearer(req: IncomingMessage): string | undefined {
  const own = req.headers['x-kravinn-token'];
  if (typeof own === 'string' && own.length > 0) {
    return own;
  }
  const header = req.headers.authorization;
  if (!header) {
    return undefined;
  }
  const match = /^Bearer\s+(.+)$/i.exec(header);
  return match ? match[1] : undefined;
}

async function readBody(req: IncomingMessage): Promise<Record<string, unknown>> {
  return new Promise((resolve) => {
    let size = 0;
    const chunks: Buffer[] = [];
    req.on('data', (chunk: Buffer) => {
      size += chunk.length;
      if (size > MAX_REQUEST_BYTES) {
        req.destroy();
        resolve({});
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')) as Record<string, unknown>);
      } catch {
        resolve({});
      }
    });
    req.on('error', () => resolve({}));
  });
}

function send(res: ServerResponse, status: number, body: unknown): void {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}

/** Every IPv4 address this machine answers on, best one first. */
export function localAddresses(): string[] {
  const found: string[] = [];
  for (const entries of Object.values(os.networkInterfaces())) {
    for (const entry of entries ?? []) {
      if (entry.family === 'IPv4' && !entry.internal) {
        found.push(entry.address);
      }
    }
  }
  // A private LAN address is the one the phone can actually reach.
  found.sort((a, b) => Number(isPrivate(b)) - Number(isPrivate(a)));
  return found;
}

function isPrivate(ip: string): boolean {
  return ip.startsWith('192.168.') || ip.startsWith('10.') || /^172\.(1[6-9]|2\d|3[01])\./.test(ip);
}
