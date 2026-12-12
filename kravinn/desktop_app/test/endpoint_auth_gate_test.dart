import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Which endpoints may be reached without a session token.
///
/// This reads the source rather than driving a live server, because the request
/// handler lives inside the desktop screen widget and cannot be exercised on its
/// own. It is a guard against one specific mistake that has already happened
/// once, not a substitute for running the app.
///
/// The mistake: `/pair/status` was added with a comment saying it sat outside
/// the token check, but it was never added to the exemption. Every poll answered
/// 401, so a phone waited two minutes and reported that it had not been
/// approved — after somebody had approved it.
void main() {
  final source =
      File('lib/screens/desktop_home_screen.dart').readAsStringSync();

  test('pairing and the approval poll are exempt from the token check', () {
    // Both are reached before a token exists, so requiring one makes them
    // permanently unanswerable.
    expect(source.contains("request.uri.path == '/pair'"), isTrue);
    expect(source.contains("request.uri.path == '/pair/status'"), isTrue);
    expect(source.contains("request.uri.path == '/api/pair/status'"), isTrue);

    expect(
      source.contains('!isPairingRequest && !isApprovalPoll && !isDeviceSessionValid'),
      isTrue,
      reason: 'the approval poll is behind the token gate again, so a phone '
          'will never learn that it was approved',
    );
  });

  test('the approval poll does not fall into the pairing-code branch', () {
    // It must be exempt from the token check without being treated as a
    // pairing attempt, or it would be run through the code-checking path with
    // no code to check.
    final gate = source.indexOf('final isApprovalPoll =');
    final branch = source.indexOf('if (isPairingRequest) {');
    expect(gate, isNot(-1));
    expect(branch, isNot(-1));

    final branchCondition = source.substring(branch, branch + 40);
    expect(branchCondition.contains('isApprovalPoll'), isFalse,
        reason: 'the poll would be handled as a pairing attempt');
  });

  test('every other endpoint still needs a token', () {
    // The exemption list is exactly two things. Anything else that serves
    // project data must stay behind the gate.
    for (final path in const [
      '/project',
      '/decisions',
      '/agent/deploy',
      '/agent/review',
      '/agent/command-verdict',
      '/report/download',
    ]) {
      expect(
        source.contains("isApprovalPoll = request.uri.path == '$path'"),
        isFalse,
        reason: '$path was added to the no-token exemption',
      );
    }
  });
}
