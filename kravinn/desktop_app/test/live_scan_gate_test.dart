import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/live_scan_gate.dart';

void main() {
  late LiveScanGate gate;

  setUp(() => gate = LiveScanGate());

  test('the first check always scans', () {
    expect(gate.shouldScan('a:1:2'), isTrue);
  });

  test('an unchanged folder is not scanned again', () {
    expect(gate.shouldScan('a:1:2'), isTrue);
    expect(gate.shouldScan('a:1:2'), isFalse);
    expect(gate.shouldScan('a:1:2'), isFalse);
  });

  test('a changed folder is always scanned', () {
    // The failure that matters. If this returned false the app would look
    // healthy and quietly stop reflecting the project.
    gate.shouldScan('a:1:2');
    expect(gate.shouldScan('a:1:3'), isTrue);
    expect(gate.shouldScan('b:9:9'), isTrue);
  });

  test('a folder that changes back is scanned again', () {
    // Only the last scanned state is remembered, so reverting an edit is a
    // change like any other rather than something the gate thinks it has
    // already seen.
    gate.shouldScan('a:1:2');
    expect(gate.shouldScan('a:1:3'), isTrue);
    expect(gate.shouldScan('a:1:2'), isTrue);
  });

  test('an unavailable fingerprint fails towards scanning', () {
    // The cheap check can throw — an unreadable folder, a deleted project. The
    // safe answer is to do the real work, not to skip it.
    expect(gate.shouldScan(null), isTrue);
    expect(gate.shouldScan(''), isTrue);
  });

  test('a failed check does not overwrite what was last scanned', () {
    gate.shouldScan('a:1:2');
    expect(gate.shouldScan(null), isTrue);
    expect(gate.shouldScan('a:1:2'), isFalse,
        reason: 'a failed check must not make the gate forget the real state');
  });

  test('opening a project resets the gate', () {
    // Two different folders can produce the same fingerprint — same file
    // count, same total bytes, same newest timestamp. A project switch must
    // never be skipped because of that coincidence.
    gate.shouldScan('a:1:2');
    expect(gate.shouldScan('a:1:2'), isFalse);

    gate.reset();
    expect(gate.lastFingerprint, isNull);
    expect(gate.shouldScan('a:1:2'), isTrue);
  });
}
