import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/device_approval_service.dart';

void main() {
  _disconnectTests();

  setUp(() {
    final temp = Directory.systemTemp.createTempSync('kravinn-approvals');
    DeviceApprovalService.storeDirectoryOverride = temp.path;
    addTearDown(() {
      DeviceApprovalService.storeDirectoryOverride = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
  });

  DeviceApprovalService service() => DeviceApprovalService();

  test('a correct code earns a queue place, not a session', () {
    final approvals = service();
    expect(approvals.pending, isNull);

    final request = approvals.open(
      deviceId: 'dev-1',
      label: 'OnePlus · CPH2449 · Android 14',
      address: '192.168.1.42',
    );

    expect(approvals.pending?.requestId, request.requestId);
    expect(approvals.isTrusted('dev-1'), isFalse,
        reason: 'asking must not be the same as being trusted');

    // Nothing to collect until somebody decides.
    expect(approvals.collect(request.requestId).decided, isFalse);
  });

  test('the confirmation number is two digits and shown to both sides', () {
    final request = service().open(
      deviceId: 'dev-1',
      label: 'phone',
      address: '10.0.0.2',
    );

    expect(request.confirmation.length, 2);
    expect(int.tryParse(request.confirmation), isNotNull);
    // It has to reach the phone, so it is part of the wire payload.
    expect(request.toJson()['confirmation'], request.confirmation);
  });

  test('approving hands over the token exactly once', () {
    final approvals = service();
    final request =
        approvals.open(deviceId: 'dev-1', label: 'phone', address: '10.0.0.2');

    approvals.approve(request.requestId, 'token-abc');

    final first = approvals.collect(request.requestId);
    expect(first.decided, isTrue);
    expect(first.token, 'token-abc');

    // A second read must not produce the token again: one request, one session.
    final second = approvals.collect(request.requestId);
    expect(second.decided, isFalse);
    expect(second.token, isNull);
  });

  test('denying reports a decision with no token', () {
    final approvals = service();
    final request =
        approvals.open(deviceId: 'dev-1', label: 'phone', address: '10.0.0.2');

    approvals.deny(request.requestId);

    final outcome = approvals.collect(request.requestId);
    expect(outcome.decided, isTrue);
    expect(outcome.token, isNull);
    expect(approvals.isTrusted('dev-1'), isFalse,
        reason: 'a denied device was trusted anyway');
    expect(approvals.pending, isNull);
  });

  test('a decision for a different request is ignored', () {
    // Otherwise a client could name somebody else's pending request and have
    // it approved on its behalf.
    final approvals = service();
    final request =
        approvals.open(deviceId: 'dev-1', label: 'phone', address: '10.0.0.2');

    approvals.approve('req_somethingelse', 'token-abc');

    expect(approvals.pending?.requestId, request.requestId,
        reason: 'the pending request was cleared by an unrelated id');
    expect(approvals.collect(request.requestId).decided, isFalse);
    expect(approvals.isTrusted('dev-1'), isFalse);
  });

  test('an approved device is remembered across restarts', () {
    final first = service();
    final request = first.open(
      deviceId: 'dev-1',
      label: 'OnePlus · CPH2449',
      address: '192.168.1.42',
    );
    first.approve(request.requestId, 'token-abc');
    expect(first.isTrusted('dev-1'), isTrue);

    // A fresh instance stands in for the next launch.
    final reopened = service()..restore();
    expect(reopened.isTrusted('dev-1'), isTrue,
        reason: 'an approved phone would have to be approved again every launch');
    expect(reopened.trusted.single.label, 'OnePlus · CPH2449');
  });

  test('revoking makes the device ask again, and survives a restart', () {
    final approvals = service();
    final request =
        approvals.open(deviceId: 'dev-1', label: 'phone', address: '10.0.0.2');
    approvals.approve(request.requestId, 'token-abc');

    approvals.revoke('dev-1');
    expect(approvals.isTrusted('dev-1'), isFalse);

    final reopened = service()..restore();
    expect(reopened.isTrusted('dev-1'), isFalse,
        reason: 'a revoked device came back after a restart');
    expect(reopened.trusted, isEmpty);
  });

  test('the same device asking many times keeps one number', () {
    // Reproduces a real bug. The phone pairs by firing at every address it can
    // think of at once — /pair and /api/pair per IP, plus loopback fallbacks —
    // and several of those reach this desktop. Each arrival used to mint a new
    // number and replace the pending request, so the desktop showed the last
    // one while the phone showed the first: the numbers never matched. Worse,
    // the phone then polled a request that had been thrown away, so approving
    // did nothing and it waited until it timed out.
    final approvals = service();

    final first = approvals.open(
      deviceId: 'dev-1',
      label: 'OnePlus · CPH2449',
      address: '192.168.1.42',
    );

    // The rest of the burst.
    for (var i = 0; i < 5; i++) {
      final again = approvals.open(
        deviceId: 'dev-1',
        label: 'OnePlus · CPH2449',
        address: '192.168.1.42',
      );
      expect(again.confirmation, first.confirmation,
          reason: 'the number changed between the phone and the desktop');
      expect(again.requestId, first.requestId,
          reason: 'the phone would poll a request that no longer exists');
    }

    // And approving the request the phone actually knows about must work.
    approvals.approve(first.requestId, 'token-abc');
    final outcome = approvals.collect(first.requestId);
    expect(outcome.decided, isTrue);
    expect(outcome.token, 'token-abc');
  });

  test('a different device still replaces the waiting request', () {
    // The de-duplication is per device, not a blanket "ignore new requests".
    final approvals = service();
    final mine =
        approvals.open(deviceId: 'dev-1', label: 'mine', address: '10.0.0.2');
    final other =
        approvals.open(deviceId: 'dev-2', label: 'other', address: '10.0.0.3');

    expect(other.requestId, isNot(mine.requestId));
    expect(approvals.pending?.deviceId, 'dev-2');
  });

  test('only one request is held at a time', () {
    // Two prompts on screen at once is how the wrong one gets approved.
    final approvals = service();
    approvals.open(deviceId: 'dev-1', label: 'first', address: '10.0.0.2');
    final second =
        approvals.open(deviceId: 'dev-2', label: 'second', address: '10.0.0.3');

    expect(approvals.pending?.requestId, second.requestId);
    expect(approvals.pending?.label, 'second');
  });

  test('an unanswered request goes stale rather than waiting forever', () {
    final stale = PendingDevice(
      requestId: 'req_old',
      confirmation: '42',
      deviceId: 'dev-1',
      label: 'phone',
      address: '10.0.0.2',
      requestedAt: DateTime.now().subtract(const Duration(minutes: 5)),
    );
    expect(stale.isStale, isTrue);

    final fresh = PendingDevice(
      requestId: 'req_new',
      confirmation: '42',
      deviceId: 'dev-1',
      label: 'phone',
      address: '10.0.0.2',
      requestedAt: DateTime.now(),
    );
    expect(fresh.isStale, isFalse);
  });

  test('an unknown device id is never trusted', () {
    final approvals = service();
    expect(approvals.isTrusted(null), isFalse);
    expect(approvals.isTrusted(''), isFalse);
    expect(approvals.isTrusted('never-seen'), isFalse);
  });
}

void _disconnectTests() {
  setUp(() {
    final temp = Directory.systemTemp.createTempSync('kravinn-disconnect');
    DeviceApprovalService.storeDirectoryOverride = temp.path;
    addTearDown(() {
      DeviceApprovalService.storeDirectoryOverride = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
  });

  test('disconnecting withdraws trust, so reconnecting needs approval', () {
    // The point of the change: a device that could walk back in silently was
    // never really disconnected.
    final approvals = DeviceApprovalService();
    final request = approvals.open(
      deviceId: 'dev-1',
      label: 'OnePlus · CPH2449',
      address: '192.168.1.42',
    );
    approvals.approve(request.requestId, 'token-abc');
    expect(approvals.isTrusted('dev-1'), isTrue);

    // What disconnect does on either side.
    approvals.revoke('dev-1');

    expect(approvals.isTrusted('dev-1'), isFalse,
        reason: 'the device would reconnect without being approved again');

    // And the next scan queues a fresh request rather than being waved through.
    final again = approvals.open(
      deviceId: 'dev-1',
      label: 'OnePlus · CPH2449',
      address: '192.168.1.42',
    );
    expect(again.requestId, isNot(request.requestId));
    expect(approvals.pending?.deviceId, 'dev-1');
    expect(approvals.isTrusted('dev-1'), isFalse);
  });

  test('withdrawn trust stays withdrawn after a restart', () {
    final approvals = DeviceApprovalService();
    final request =
        approvals.open(deviceId: 'dev-1', label: 'phone', address: '10.0.0.2');
    approvals.approve(request.requestId, 'token-abc');
    approvals.revoke('dev-1');

    final reopened = DeviceApprovalService()..restore();
    expect(reopened.isTrusted('dev-1'), isFalse,
        reason: 'a disconnected device came back trusted after a restart');
  });
}
