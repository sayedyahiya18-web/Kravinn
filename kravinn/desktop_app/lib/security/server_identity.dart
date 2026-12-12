import 'dart:convert';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// The desktop's TLS identity: a certificate it generates for itself, and the
/// fingerprint a phone uses to recognise it.
///
/// There is no certificate authority here and there cannot be one — the desktop
/// is reached at whatever local address it happens to have, and no CA issues
/// certificates for `192.168.1.7`. So the certificate is self-signed, and the
/// trust comes from somewhere else: the QR code.
///
/// The QR already carries the pairing code over a channel an attacker on the
/// network cannot touch — the user's eyes. Putting the certificate's
/// fingerprint in it too means the phone learns, out of band, exactly which
/// certificate to expect. It then refuses every other one. That gives both
/// halves of what a CA would have provided: the traffic is encrypted, and the
/// phone knows it is talking to this desktop rather than to something that
/// answered first.
class ServerIdentity {
  /// The PEM certificate served to clients.
  final String certificatePem;

  /// The matching private key. Never leaves the machine.
  final String privateKeyPem;

  /// SHA-256 of the certificate's DER bytes, lowercase hex.
  ///
  /// This is the value that travels in the QR and that the phone pins. It is
  /// the same digest a browser shows as a certificate thumbprint.
  final String fingerprint;

  const ServerIdentity({
    required this.certificatePem,
    required this.privateKeyPem,
    required this.fingerprint,
  });

  /// Where the identity is kept between runs.
  ///
  /// It has to be stable: a new certificate on every launch would mean a new
  /// fingerprint, and every paired phone would refuse to connect until it
  /// scanned a fresh QR. Generated once, then reused.
  static Directory _storeDirectory() {
    final env = Platform.environment;
    final home = env['APPDATA'] ?? env['USERPROFILE'] ?? env['HOME'] ?? '.';
    final dir = Directory('$home${Platform.pathSeparator}.kravinn'
        '${Platform.pathSeparator}tls');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  static File _certFile() =>
      File('${_storeDirectory().path}${Platform.pathSeparator}server.crt');

  static File _keyFile() =>
      File('${_storeDirectory().path}${Platform.pathSeparator}server.key');

  /// Loads the stored identity, generating one the first time.
  ///
  /// Returns null when a certificate cannot be produced at all, which is the
  /// signal to the caller that it must decide between serving in the clear and
  /// not serving. That decision is deliberately not made here.
  static Future<ServerIdentity?> loadOrCreate() async {
    try {
      final certFile = _certFile();
      final keyFile = _keyFile();

      if (await certFile.exists() && await keyFile.exists()) {
        final certificatePem = await certFile.readAsString();
        final privateKeyPem = await keyFile.readAsString();
        final fingerprint = fingerprintOf(certificatePem);
        if (fingerprint != null) {
          return ServerIdentity(
            certificatePem: certificatePem,
            privateKeyPem: privateKeyPem,
            fingerprint: fingerprint,
          );
        }
        // A stored certificate we cannot read the fingerprint of is worse than
        // none, because the QR would advertise something the phone cannot
        // match. Replace it.
        debugPrint('Kravinn: stored certificate unreadable, regenerating');
      }

      return await _generate();
    } catch (e) {
      debugPrint('Kravinn: could not prepare a TLS identity: $e');
      return null;
    }
  }

  /// Throws away the stored identity so the next start makes a new one.
  ///
  /// Every paired device has to scan a new QR afterwards, since the fingerprint
  /// they pinned no longer exists.
  static Future<void> reset() async {
    try {
      final cert = _certFile();
      final key = _keyFile();
      if (await cert.exists()) await cert.delete();
      if (await key.exists()) await key.delete();
    } catch (e) {
      debugPrint('Kravinn: could not clear the TLS identity: $e');
    }
  }

  static Future<ServerIdentity?> _generate() async {
    try {
      final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
      final privateKey = pair.privateKey as RSAPrivateKey;
      final publicKey = pair.publicKey as RSAPublicKey;

      // The common name is cosmetic: the phone matches on the fingerprint, not
      // on a hostname, because the address changes with the network.
      final csr = X509Utils.generateRsaCsrPem(
        {'CN': 'Kravinn Desktop', 'O': 'Kravinn'},
        privateKey,
        publicKey,
      );

      final certificatePem = X509Utils.generateSelfSignedCertificate(
        privateKey,
        csr,
        // Long-lived on purpose. This certificate identifies one machine to one
        // phone; rotating it forces every paired device to re-scan, and the
        // security here comes from the pinned fingerprint rather than from a
        // short validity window.
        3650,
      );

      final privateKeyPem = CryptoUtils.encodeRSAPrivateKeyToPem(privateKey);
      final fingerprint = fingerprintOf(certificatePem);
      if (fingerprint == null) return null;

      await _certFile().writeAsString(certificatePem);
      await _keyFile().writeAsString(privateKeyPem);

      return ServerIdentity(
        certificatePem: certificatePem,
        privateKeyPem: privateKeyPem,
        fingerprint: fingerprint,
      );
    } catch (e) {
      debugPrint('Kravinn: could not generate a certificate: $e');
      return null;
    }
  }

  /// SHA-256 over the certificate's DER bytes, lowercase hex.
  ///
  /// The digest is taken over the DER rather than the PEM text so that it does
  /// not change with line wrapping or trailing whitespace, and so it matches
  /// what the phone computes from the certificate it is handed.
  static String? fingerprintOf(String certificatePem) {
    try {
      final body = certificatePem
          .replaceAll('-----BEGIN CERTIFICATE-----', '')
          .replaceAll('-----END CERTIFICATE-----', '')
          .replaceAll(RegExp(r'\s'), '');
      if (body.isEmpty) return null;

      final der = base64.decode(body);
      return sha256.convert(der).toString();
    } catch (e) {
      debugPrint('Kravinn: could not fingerprint a certificate: $e');
      return null;
    }
  }

  /// A SecurityContext that serves this identity.
  SecurityContext toSecurityContext() {
    return SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(utf8.encode(certificatePem))
      ..usePrivateKeyBytes(utf8.encode(privateKeyPem));
  }

  /// The fingerprint grouped for a human to read off a screen.
  String get readableFingerprint {
    final out = <String>[];
    for (var i = 0; i + 4 <= fingerprint.length && out.length < 8; i += 4) {
      out.add(fingerprint.substring(i, i + 4));
    }
    return out.join(' ');
  }
}
