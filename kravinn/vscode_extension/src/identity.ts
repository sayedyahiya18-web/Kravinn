import * as crypto from 'crypto';
import * as fs from 'fs';
import * as path from 'path';
import selfsigned from 'selfsigned';

/**
 * The TLS identity this machine serves under.
 *
 * The phone pins the certificate's fingerprint from the QR code and refuses
 * any other one, which is what stops something else on the network answering
 * in the editor's place. The identity therefore has to survive a restart: a
 * certificate regenerated on every launch would break every phone already
 * paired.
 */
export interface ServerIdentity {
  certificatePem: string;
  privateKeyPem: string;
  /** Lowercase hex SHA-256 of the certificate DER, as the phone expects. */
  fingerprint: string;
}

/** SHA-256 of the DER inside a PEM certificate, or null if it cannot be read. */
export function fingerprintOf(certificatePem: string): string | null {
  try {
    const body = certificatePem
      .replace('-----BEGIN CERTIFICATE-----', '')
      .replace('-----END CERTIFICATE-----', '')
      .replace(/\s/g, '');
    if (!body) {
      return null;
    }
    return crypto.createHash('sha256').update(Buffer.from(body, 'base64')).digest('hex');
  } catch {
    return null;
  }
}

/**
 * Loads the stored identity, generating one the first time.
 *
 * [storageDir] is the extension's own global storage, so nothing is written
 * into the user's project.
 */
export function loadOrCreate(storageDir: string): ServerIdentity | null {
  const certFile = path.join(storageDir, 'server.crt');
  const keyFile = path.join(storageDir, 'server.key');

  try {
    fs.mkdirSync(storageDir, { recursive: true });

    if (fs.existsSync(certFile) && fs.existsSync(keyFile)) {
      const certificatePem = fs.readFileSync(certFile, 'utf8');
      const privateKeyPem = fs.readFileSync(keyFile, 'utf8');
      const fingerprint = fingerprintOf(certificatePem);
      if (fingerprint) {
        return { certificatePem, privateKeyPem, fingerprint };
      }
      // A stored certificate whose fingerprint cannot be read is worse than
      // none: the QR would advertise something the phone can never match.
    }

    return generate(certFile, keyFile);
  } catch {
    return null;
  }
}

function generate(certFile: string, keyFile: string): ServerIdentity | null {
  try {
    const attrs = [{ name: 'commonName', value: 'Kravinn' }];
    const pems = selfsigned.generate(attrs, {
      keySize: 2048,
      days: 3650,
      algorithm: 'sha256',
      extensions: [
        { name: 'basicConstraints', cA: false },
        {
          name: 'keyUsage',
          digitalSignature: true,
          keyEncipherment: true,
        },
        { name: 'extKeyUsage', serverAuth: true },
      ],
    });

    const fingerprint = fingerprintOf(pems.cert);
    if (!fingerprint) {
      return null;
    }

    fs.writeFileSync(certFile, pems.cert, { mode: 0o600 });
    fs.writeFileSync(keyFile, pems.private, { mode: 0o600 });

    return {
      certificatePem: pems.cert,
      privateKeyPem: pems.private,
      fingerprint,
    };
  } catch {
    return null;
  }
}
