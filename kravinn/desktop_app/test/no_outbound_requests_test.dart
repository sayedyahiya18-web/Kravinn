import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The desktop app serves. It never calls out.
///
/// This is the product's central claim — "there is no server in the middle" —
/// and it is also what the Store submission tells a reviewer in so many words:
/// "Kravinn makes no outbound network requests." A single `http.get` added
/// later would make that statement false in a document Microsoft has on file.
///
/// It is also why `internetClient` is not declared. The capability was in the
/// manifest with a justification copied from the phone app — "Firebase
/// Authentication sign-in" — for an app that has no sign-in at all. An unused
/// capability is a question a reviewer has to ask, and a wrong answer to it is
/// worse than the question.
void main() {
  final dartFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  /// Lines that are code rather than comment, so a doc comment may still
  /// describe what was removed and why.
  List<({int number, String text})> codeLines(File file) {
    final out = <({int number, String text})>[];
    var inBlock = false;
    final lines = file.readAsLinesSync();

    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      if (inBlock) {
        if (trimmed.contains('*/')) inBlock = false;
        continue;
      }
      if (trimmed.startsWith('/*')) {
        if (!trimmed.contains('*/')) inBlock = true;
        continue;
      }
      if (trimmed.startsWith('///') || trimmed.startsWith('//')) continue;
      out.add((number: i + 1, text: lines[i]));
    }
    return out;
  }

  test('no code dials a host on the internet', () {
    final offenders = <String>[];
    // Loopback and the machine's own LAN address are not the internet. A
    // literal host anywhere else is.
    const allowed = ['127.0.0.1', 'localhost', '0.0.0.0'];

    for (final file in dartFiles) {
      for (final line in codeLines(file)) {
        for (final match
            in RegExp(r'''https?://([^'"\s/]+)''').allMatches(line.text)) {
          final host = match.group(1)!;
          if (host.startsWith(r'$') || allowed.any(host.startsWith)) continue;
          offenders.add('${file.path}:${line.number}  ${line.text.trim()}');
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'the desktop app must not reach the internet:\n'
            '${offenders.join('\n')}');
  });

  test('there is no HTTP client at all, only a server', () {
    final offenders = <String>[];
    final client = RegExp(r'\bHttpClient\b|\bSocket\.connect\b|'
        r'package:http/|\bWebSocket\.connect\b');

    for (final file in dartFiles) {
      for (final line in codeLines(file)) {
        if (client.hasMatch(line.text)) {
          offenders.add('${file.path}:${line.number}  ${line.text.trim()}');
        }
      }
    }

    expect(offenders, isEmpty,
        reason: 'the desktop app opens exactly one socket, and it listens:\n'
            '${offenders.join('\n')}');
  });

  test('no dependency that could reach out is declared', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final dependencies = pubspec
        .split(RegExp(r'^dev_dependencies:', multiLine: true))
        .first;

    for (final package in const ['http:', 'dio:', 'web_socket_channel:',
        'firebase_core:', 'firebase_auth:']) {
      expect(dependencies.contains(package), isFalse,
          reason: '$package belongs to the phone app, not this one');
    }
  });

  test('runtime font fetching is off, so opening the app tells nobody', () {
    // google_fonts otherwise fetches each face from Google the first time it
    // is needed, which would be an outbound request on launch.
    expect(File('lib/main.dart').readAsStringSync(),
        contains('GoogleFonts.config.allowRuntimeFetching = false'));
  });

  test('the manifest does not ask for internet access it never uses', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final capabilities = RegExp(r'^\s*capabilities:\s*(.+)$', multiLine: true)
        .firstMatch(pubspec)
        ?.group(1);

    expect(capabilities, isNotNull);
    expect(capabilities, isNot(contains('internetClient')),
        reason: 'the app makes no outbound request, so declaring '
            'internetClient contradicts both the privacy notice and the '
            'capability justification filed with the Store');
    expect(capabilities, contains('privateNetworkClientServer'),
        reason: 'the phone connects inbound over the LAN, which is this');
  });
}
