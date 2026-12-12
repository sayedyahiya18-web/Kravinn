import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/project_slot.dart';

/// The QR code is the only place the certificate fingerprint reaches the phone.
///
/// The desktop used to also print it under the pairing code so somebody could
/// compare it by eye. That line is gone — it was raw hex on the first screen a
/// person sees — which leaves this as the sole channel. A self-signed
/// certificate is only trustworthy because the fingerprint travels beside it out
/// of band, so if `fp=` ever falls out of the payload the phone has nothing to
/// pin and anything on the network can answer in the desktop's place.
void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('kravinn-qr');
    ProjectSlot.storeDirectoryOverride = temp.path;
  });

  tearDown(() {
    ProjectSlot.storeDirectoryOverride = null;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ProjectSlot slotWithFingerprint(String? fingerprint) {
    final slot = ProjectSlot()..certificateFingerprint = fingerprint;
    slot.open(
      Directory.systemTemp.createTempSync('kravinn-proj').path,
      localIp: '192.168.1.6',
      alternateIps: const ['192.168.1.6'],
    );
    return slot;
  }

  const fingerprint =
      'b9ea55b08bc4f1e4e50b674b7452c2a8b9ea55b08bc4f1e4e50b674b7452c2a8';

  test('the QR payload carries the fingerprint the phone must pin', () {
    final slot = slotWithFingerprint(fingerprint);
    expect(slot.project!.qrPayload, contains('fp=$fingerprint'));
  });

  test('the fingerprint is 64 hex characters, as the phone expects', () {
    // The phone matches [?&]fp=([0-9a-fA-F]{64}); a shorter or grouped form
    // would be silently ignored and it would pin nothing.
    final slot = slotWithFingerprint(fingerprint);
    final match =
        RegExp(r'[?&]fp=([0-9a-fA-F]{64})').firstMatch(slot.project!.qrPayload);
    expect(match, isNotNull,
        reason: 'the phone would not recognise this fingerprint');
    expect(match!.group(1), fingerprint);
  });

  test('reissuing the code keeps the fingerprint in the payload', () {
    // The QR is minted before the certificate exists and reissued once there is
    // a fingerprint to advertise. The reissue is the step that matters.
    final slot = ProjectSlot();
    slot.open(
      Directory.systemTemp.createTempSync('kravinn-proj').path,
      localIp: '192.168.1.6',
      alternateIps: const [],
    );
    expect(slot.project!.qrPayload, isNot(contains('fp=')));

    slot.certificateFingerprint = fingerprint;
    slot.refreshEndpoints(localIp: '192.168.1.6', alternateIps: const []);

    expect(slot.project!.qrPayload, contains('fp=$fingerprint'));
  });

  test('rotating the pairing code does not drop the fingerprint', () {
    final slot = slotWithFingerprint(fingerprint);
    slot.rotateCode(localIp: '192.168.1.6', alternateIps: const []);
    expect(slot.project!.qrPayload, contains('fp=$fingerprint'));
  });

  test('with no certificate the payload advertises none', () {
    // The server refuses to start without TLS, so this state is not served —
    // but the payload must not invent a fingerprint either.
    final slot = slotWithFingerprint(null);
    expect(slot.project!.qrPayload, isNot(contains('fp=')));
  });
}
