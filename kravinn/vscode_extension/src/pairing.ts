import * as crypto from 'crypto';

/**
 * Who is allowed to read this workspace, and for how long.
 *
 * A phone has to present a code the user can see on screen before it is given
 * a session token, and the token expires. The code is minted with a
 * cryptographic random source: a predictable pairing code is the same as no
 * code at all.
 */
export const CODE_LIFETIME_SECONDS = 180;
const SESSION_LIFETIME_MS = 12 * 60 * 60 * 1000;
const MAX_ATTEMPTS = 5;
const LOCKOUT_MS = 60 * 1000;

interface Session {
  token: string;
  deviceId: string;
  label: string;
  expiresAt: number;
}

export type ClaimResult =
  | { ok: true; token: string; expiresAt: number }
  | { ok: false; reason: string };

export class PairingService {
  private code = '';
  private codeExpiresAt = 0;
  private sessions = new Map<string, Session>();
  private failures = 0;
  private lockedUntil = 0;

  get hasActiveSession(): boolean {
    this.sweep();
    return this.sessions.size > 0;
  }

  get connectedLabel(): string {
    this.sweep();
    const first = this.sessions.values().next();
    return first.done ? '' : first.value.label;
  }

  get secondsRemaining(): number {
    const left = Math.ceil((this.codeExpiresAt - Date.now()) / 1000);
    return left > 0 ? left : 0;
  }

  /** Mints a fresh code. Returns it as six digits, unspaced. */
  rotateCode(): string {
    const pin = 100000 + crypto.randomInt(900000);
    this.code = String(pin);
    this.codeExpiresAt = Date.now() + CODE_LIFETIME_SECONDS * 1000;
    return this.code;
  }

  /**
   * True once the code has expired and no phone is paired.
   *
   * A paired phone stops the countdown, so pairing is never dropped just
   * because a timer came round.
   */
  needsNewCode(): boolean {
    if (this.hasActiveSession) {
      return false;
    }
    return Date.now() >= this.codeExpiresAt;
  }

  /**
   * Checks a code from a phone.
   *
   * Accepts it however the phone sent it: bare digits, spaced digits, or the
   * whole `kravinn-pairing://` payload the QR carries.
   */
  claim(raw: string, deviceId: string, label: string): ClaimResult {
    if (Date.now() < this.lockedUntil) {
      return { ok: false, reason: 'too many attempts' };
    }

    const offered = normalise(raw);
    // An empty submission is not a guess. Counting it would let anything that
    // merely probes the pairing route lock the real phone out.
    if (!offered) {
      return { ok: false, reason: 'no code was sent' };
    }
    if (!this.code || Date.now() >= this.codeExpiresAt) {
      return { ok: false, reason: 'the code on screen has expired' };
    }

    if (!constantTimeEquals(offered, this.code)) {
      this.failures += 1;
      if (this.failures >= MAX_ATTEMPTS) {
        this.lockedUntil = Date.now() + LOCKOUT_MS;
        this.failures = 0;
      }
      return { ok: false, reason: 'that code does not match' };
    }

    this.failures = 0;
    const token = newToken();
    const expiresAt = Date.now() + SESSION_LIFETIME_MS;
    this.sessions.set(token, { token, deviceId, label, expiresAt });
    // The code is spent. Reusing one would let a second device in on a code
    // the user only meant to show once.
    this.code = '';
    this.codeExpiresAt = 0;
    return { ok: true, token, expiresAt };
  }

  /** The session for [token], or null when it is unknown or expired. */
  session(token: string | undefined): Session | null {
    if (!token) {
      return null;
    }
    this.sweep();
    return this.sessions.get(token) ?? null;
  }

  /** Drops every session. The next phone in has to pair from scratch. */
  revokeAll(): void {
    this.sessions.clear();
  }

  private sweep(): void {
    const now = Date.now();
    for (const [token, session] of this.sessions) {
      if (session.expiresAt <= now) {
        this.sessions.delete(token);
      }
    }
  }
}

function normalise(raw: string): string {
  let value = raw.trim();
  if (value.includes('kravinn-pairing://')) {
    const withoutQuery = value.split('?')[0];
    const lastSegment = withoutQuery.split('/').pop() ?? '';
    value = lastSegment.split('-')[0];
  }
  return value.replace(/[^0-9]/g, '');
}

function newToken(): string {
  return crypto.randomBytes(32).toString('base64url');
}

/** Compares without leaking, through timing, how much of the code matched. */
function constantTimeEquals(a: string, b: string): boolean {
  if (a.length !== b.length) {
    return false;
  }
  let difference = 0;
  for (let i = 0; i < a.length; i++) {
    difference |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return difference === 0;
}
