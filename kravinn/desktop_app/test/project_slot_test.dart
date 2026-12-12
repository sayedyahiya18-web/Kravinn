import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/security/telemetry_dto.dart';
import 'package:desktop_app/services/project_slot.dart';

const _projectA = r'E:\work\alpha';
const _projectB = r'E:\work\beta';

ProjectSlot slotWith(String path) {
  final slot = ProjectSlot();
  slot.open(path, localIp: '192.168.1.6', alternateIps: const ['192.168.1.6']);
  return slot;
}

/// Pairs a device by presenting the code shown on screen.
String pairWith(ProjectSlot slot) {
  final code = slot.project!.pairingPin.replaceAll(' ', '');
  final token = slot.authenticate(code);
  expect(token, isNotNull, reason: 'the code on screen did not pair');
  return token!;
}

void main() {
  // The store is redirected per test. Without this a run rewrites the real
  // ~/.kravinn store and the desktop app reopens a folder from a test fixture.
  setUp(() {
    final temp = Directory.systemTemp.createTempSync('kravinn-slot-store');
    ProjectSlot.storeDirectoryOverride = temp.path;
    addTearDown(() {
      ProjectSlot.storeDirectoryOverride = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
  });

  test('the open project gets a code and a QR that names it', () {
    final slot = slotWith(_projectA);
    final project = slot.project!;

    expect(slot.hasProject, isTrue);
    expect(project.pairingPin, isNotEmpty);
    expect(project.qrPayload, isNotEmpty);

    // The QR carries the project so the phone knows which folder it landed on
    // and can label its own telemetry with it.
    expect(project.qrPayload.contains('project=${project.projectKey}'), isTrue);
    expect(project.qrPayload.contains(Uri.encodeQueryComponent('alpha')), isTrue);
  });

  test('only one project is ever open', () {
    final slot = slotWith(_projectA);
    slot.open(_projectB, localIp: '192.168.1.6', alternateIps: const []);

    expect(slot.project!.projectPath, _projectB);
    expect(slot.project!.projectKey, TelemetryDto.projectKey(_projectB));
  });

  test('opening another folder retires the session paired to the old one', () {
    // The token was issued for a folder that is no longer open. Honouring it
    // would serve one project's telemetry under another project's name.
    final slot = slotWith(_projectA);
    final token = pairWith(slot);
    expect(slot.forToken(token), isNotNull);

    slot.open(_projectB, localIp: '192.168.1.6', alternateIps: const []);

    expect(slot.forToken(token), isNull,
        reason: 'a token for the closed project still resolved');
  });

  test('reopening the folder already open leaves the device paired', () {
    final slot = slotWith(_projectA);
    final token = pairWith(slot);
    final pinBefore = slot.project!.pairingPin;

    final again = slot.open(_projectA, localIp: '192.168.1.6', alternateIps: const []);

    expect(again.projectKey, TelemetryDto.projectKey(_projectA));
    expect(slot.project!.pairingPin, pinBefore,
        reason: 'the code was needlessly rotated');
    expect(slot.forToken(token), isNotNull,
        reason: 'reopening the same folder unpaired its device');
  });

  test('a QR minted before the real IP was known is repointed at it', () {
    // The machine's address is discovered asynchronously, so a project opened
    // at startup mints its code against the placeholder. If that is never
    // corrected the QR names an address no device can reach.
    final slot = ProjectSlot();
    slot.open(_projectA, localIp: '192.168.1.7', alternateIps: const []);
    final project = slot.project!;

    final pinBefore = project.pairingPin;
    final token = pairWith(slot);
    expect(project.qrPayload.contains('192.168.1.7:8080'), isTrue);

    slot.refreshEndpoints(
      localIp: '192.168.1.6',
      alternateIps: const ['192.168.1.6', '10.0.0.4'],
    );

    expect(project.qrPayload.contains('192.168.1.6:8080'), isTrue,
        reason: 'the QR still points at the address nothing answers on');
    expect(project.qrPayload.contains('192.168.1.7'), isFalse);
    expect(project.qrPayload.contains('ips=10.0.0.4'), isTrue,
        reason: 'the fallback addresses should travel too');

    // Only where to reach it changed, so nothing is unpaired.
    expect(project.pairingPin, pinBefore, reason: 'the code was needlessly rotated');
    expect(slot.forToken(token), isNotNull,
        reason: 'correcting the address unpaired the device');
  });

  test('the open folder is still there after the app is closed and reopened', () {
    // A real folder, because a saved project whose folder is gone is dropped.
    final dir = Directory.systemTemp.createTempSync('kravinn-slot');
    addTearDown(() => dir.deleteSync(recursive: true));

    final first = ProjectSlot();
    first.open(dir.path, localIp: '192.168.1.6', alternateIps: const []);
    final key = first.project!.projectKey;

    // A fresh slot stands in for the next launch.
    final reopened = ProjectSlot();
    expect(reopened.hasProject, isFalse, reason: 'restore has not run yet');
    reopened.restore(localIp: '192.168.1.6', alternateIps: const []);

    expect(reopened.hasProject, isTrue, reason: 'the open folder was lost');
    expect(reopened.project!.projectKey, key);

    // The code is deliberately not saved, so a fresh one is minted.
    expect(reopened.project!.pairingPin, isNotEmpty);
    expect(reopened.project!.qrPayload.contains('project=$key'), isTrue);

    // Closing it means the next launch has nothing to restore.
    reopened.close();
    final again = ProjectSlot()
      ..restore(localIp: '192.168.1.6', alternateIps: const []);
    expect(again.hasProject, isFalse);
  });

  test('a saved folder that is gone is not restored', () {
    final gone = Directory.systemTemp.createTempSync('kravinn-slot-gone');
    final slot = ProjectSlot();
    slot.open(gone.path, localIp: '192.168.1.6', alternateIps: const []);
    gone.deleteSync(recursive: true);

    final reopened = ProjectSlot()
      ..restore(localIp: '192.168.1.6', alternateIps: const []);
    expect(reopened.hasProject, isFalse,
        reason: 'a project pointing at a folder that no longer exists came back');

    reopened.close();
  });

  test('the project key is the one the rest of the system already uses', () {
    final slot = slotWith(_projectA);
    expect(
      slot.project!.projectKey,
      TelemetryDto.projectKey(_projectA),
      reason: 'the pairing key and the telemetry key must be the same handle',
    );
  });

  test('a token only resolves if this project issued it', () {
    final slot = slotWith(_projectA);
    final token = pairWith(slot);

    expect(slot.forToken(token)?.projectPath, _projectA);

    // A token nobody issued belongs to nothing.
    expect(slot.forToken('made-up-token'), isNull);
    expect(slot.forToken(null), isNull);
    expect(slot.forToken(''), isNull);
  });

  test('rotating the code retires the session it authorised', () {
    final slot = slotWith(_projectA);
    final token = pairWith(slot);
    final pinBefore = slot.project!.pairingPin;

    slot.rotateCode(localIp: '192.168.1.6', alternateIps: const []);

    expect(slot.project!.pairingPin, isNot(pinBefore));
    expect(slot.forToken(token), isNull,
        reason: 'the old code still authorised a session after rotation');
  });

  test('closing the project drops the paired device', () {
    final slot = slotWith(_projectA);
    final token = pairWith(slot);

    slot.close();

    expect(slot.hasProject, isFalse);
    expect(slot.forToken(token), isNull);
  });

  test('a connected project stops counting down and is never rotated out', () {
    final slot = slotWith(_projectA);
    final token = pairWith(slot);
    final project = slot.project!;

    final pinAtPairing = project.pairingPin;
    project.secondsRemaining = 1;

    // Rotating clears the session, so a code that kept expiring after pairing
    // would drop the connected device every time it ran out.
    expect(slot.tick(), isFalse, reason: 'a connected project still expired');
    expect(project.secondsRemaining, 1, reason: 'the countdown kept running');
    expect(project.pairingPin, pinAtPairing);
    expect(slot.forToken(token), isNotNull,
        reason: 'the connected device was dropped by the timer');
  });

  test('the code counts down and reports the tick it runs out', () {
    final slot = slotWith(_projectA);
    final project = slot.project!;

    expect(slot.tick(), isFalse);
    expect(project.secondsRemaining, ProjectSlot.codeLifetimeSeconds - 1);

    project.secondsRemaining = 1;
    expect(slot.tick(), isTrue, reason: 'the code ran out without saying so');
    expect(slot.tick(), isFalse, reason: 'an expired code kept reporting expiry');
  });

  test('a wrong code does not pair, and an empty slot pairs nothing', () {
    final slot = slotWith(_projectA);
    final realCode = slot.project!.pairingPin.replaceAll(' ', '');
    final wrongCode = realCode == '000000' ? '111111' : '000000';

    expect(slot.authenticate(wrongCode), isNull);
    expect(slot.authenticate(null), isNull);

    final empty = ProjectSlot();
    expect(empty.authenticate(realCode), isNull);
    expect(empty.forToken('anything'), isNull);
    expect(empty.tick(), isFalse);
    expect(empty.isLockedOut, isFalse);
  });

  test('a project list from an older build is migrated once, then forgotten', () {
    final dir = Directory.systemTemp.createTempSync('kravinn-slot-legacy');
    addTearDown(() => dir.deleteSync(recursive: true));

    // What the previous multi-project build left behind.
    File('${ProjectSlot.storeDirectoryOverride}'
            '${Platform.pathSeparator}desktop_projects.json')
        .writeAsStringSync('[{"path":${jsonEncode(dir.path)},"name":"legacy"}]');

    final migrated = ProjectSlot()
      ..restore(localIp: '192.168.1.6', alternateIps: const []);
    expect(migrated.hasProject, isTrue,
        reason: 'updating the app lost the folder that was open');
    expect(migrated.project!.projectPath, dir.path);

    // Closing it must be final: the old list is gone, so nothing resurrects it.
    migrated.close();
    final next = ProjectSlot()
      ..restore(localIp: '192.168.1.6', alternateIps: const []);
    expect(next.hasProject, isFalse,
        reason: 'the old project list brought back a closed project');
  });
}
